import os
import SwiftUI
#if os(iOS)
import UIKit
#endif
import TotalityAccount
import TotalityAI
import TotalityCalendar
import TotalityClock
import TotalityContacts
import TotalityCore
import TotalityMail
import TotalityMessages
import TotalityMusic
import TotalityPhotos
import TotalityReader
import TotalitySocial
import TotalityTasks
import TotalityUI
import TotalityHealth
import TotalityGroups
import TotalityHiking
import TotalityNews
import TotalityWeather
import TotalityWeb

/// Home and whichever module is open. The Reader's model stays alive here, so Listen keeps playing
/// after the person goes back to the home screen.
struct RootView: View {
    @State private var openModule: ModuleID?
    @State private var homeLaunch: HomeLaunch?
    @State private var homeNotice: ToastNotice?
    private var open: ModuleID? {
        get { openModule }
        nonmutating set {
            guard newValue != openModule else { return }
            homeLaunch = nil
            clearShareAndAsk()
            if newValue != .web { webReturn = nil }
            openModule = newValue
        }
    }
    /// Where a web link was tapped, so leaving the page goes back there instead of Home.
    @State private var webReturn: WebReturn?

    private struct WebReturn {
        /// Nil when it was opened from Home.
        let module: ModuleID?
        /// The chat it was tapped in, when it came from Messages.
        let chat: String?
        /// The tab opened for one page, closed on the way back.
        var visit: WebModel.Visit?
    }
    /// A module asked for from search, opened once the search sheet is gone.
    @State private var pendingOpen: ModuleID?
    @State private var pendingNewsRef: ContentRef?
    @State private var newsOpenRequest = UUID()
    @State private var taskSourceRequest = UUID()
    @State private var showsUnavailableArticle = false
    @State private var homeChatNotice: String?
    @State private var audioFocus = AudioTransportCoordinator()
    #if os(iOS)
    @State private var audioModuleAfterDismiss: ModuleID?
    @State private var dockedKeyboard = false
    @State private var moduleBarHeight: CGFloat = 0
    @State private var miniPlayerHeight: CGFloat = 0
    #endif
    /// Where a module zooms out of: its tile on Home.
    // Only which module was last open, on this device. It holds no content.
    @AppStorage("home.recentModule") private var recentModule = ModuleID.reader
    @State private var reader: ReaderModel?
    @State private var calendar: CalendarModel?
    @State private var calendarPresentation: CalendarPresentation?

    private struct CalendarPresentation: Identifiable {
        enum Content {
            case invite(Data, CalendarFileSender)
            case appointment(String, AppointmentSource)
            case email(EventEmailDraft, MailModel)
            case weatherPlaces(WeatherModel)
        }

        let id = UUID()
        let content: Content
    }
    @State private var web: WebModel?
    @State private var tasks: TasksModel?
    @State private var weather: WeatherModel?
    @State private var clock: ClockModel?
    @State private var contacts: ContactsModel?
    @State private var hiking: HikingModel?
    @State private var health: HealthModel?
    @State private var ai: AIModel?
    @State private var music: MusicModel?
    @State private var news: NewsModel?
    /// A file opened during launch, before the restored session can take it.
    @State private var launchGPXURL: URL?
    @State private var launchPostURL: URL?
    @State private var heldInvite = HeldLink()
    /// A widget's link that arrived while the app was starting, opened once content is ready.
    @State private var launchWidgetLink: WidgetLink?
    @State private var launchDocURL: URL?
    /// A .gpx file opened in Totality, waiting for Hiking to be ready to take it.
    @State private var pendingGPX: PendingGPXImport?
    @State private var gpxNotice: String?
    /// Shared task lists, over Messages' Matrix connection (step 6).
    @State private var sharedLists: SharedListsModel?
    /// Groups (issue 350), over Messages' Matrix connection, and the one shown on Home, if any.
    @State private var groups: GroupsModel?
    @State private var homeGroup: String?
    @State private var handoverAfterAccount: String?
    /// The latest alert or link still looking for the group it's about.
    @State private var roomRequest: UUID?
    /// The last one whose groups have all been looked at again.
    @State private var lookedUp: UUID?
    /// A module's cover is up or still on its way down, so nothing can be presented over Home yet.
    @State private var coverIsUp = false
    /// The module whose page asked for the app bar to be put away, for a bar of its own.
    @State private var barHiddenBy: ModuleID?
    /// Social, made the first time it's opened (issue 149). It needs the sign-in, not the content key.
    private var social: SocialModel? {
        get { sharedAccess.social }
        nonmutating set { sharedAccess.social = newValue }
    }
    /// A post Social asked to send to a chat, which Messages' picker takes over (share to chat, 2026-11-26).
    @State private var shareRequest: PendingChatShare?
    /// What a card for something shared is checked against. In an object of its own: while another view draws
    /// itself, this view's `@State` reads as it was when this view last drew, and a chat's cards would compare
    /// against that for good.
    @State private var sharedAccess = SharedAccess()
    private var contentRevision: UUID {
        get { sharedAccess.revision }
        nonmutating set { sharedAccess.revision = newValue }
    }
    @State private var profileEditor: ProfileEditorSheet.Mode?
    /// Quick add from the Tasks tile, over the home page.
    @State private var quickAddingTask = false
    @State private var showingOutbox = false
    /// What Search's + Task, + Note or Ask asked for, done once the search sheet has gone.
    @State private var pendingCreate: SearchCreateRequest?
    @State private var newTaskRequest: NewTaskRequest?
    @State private var messages: MessagesModel
    @State private var messageList: SharedRoomLink?
    #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
    @State private var voiceCalls = VoiceCalls.shared

    private var voiceChats: [ChatSummary] {
        messages.chats.filter(\.canLinkCalendarCall)
            .map { $0.titled(messages.people.title(of: $0)) }
    }

    private func dialVoiceChat(_ id: String) {
        guard let chat = voiceChats.first(where: { $0.id == id }) else { return }
        Task { await voiceCalls.dial(chat) }
    }

    private var voiceWatchKey: VoiceWatchKey {
        VoiceWatchKey(
            service: voiceService.map(ObjectIdentifier.init),
            chats: Dictionary(voiceChats.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }),
            blocked: messages.blockedPeople
        )
    }

    private var chatCallRows: [String: [ChatCallRow]] {
        Dictionary(grouping: contacts?.calls ?? [], by: \.room).mapValues { $0.compactMap(\.chatRow) }
    }

    private var voiceService: MatrixMessagesService? {
        messages.connectedService as? MatrixMessagesService
    }
    #endif
    // The real mailbox, for whoever owns this device's key. `mailWiring` holds that account's vault.
    @State private var mail: MailAccountModel
    @State private var mailWiring: MailWiring
    @State private var installedMailVault: MailVault?
    // The photos of whoever owns this device's key, once it has joined the key backup.
    @State private var photos = PhotosModel(library: nil)
    @State private var photosWiring = PhotosWiring()
    /// Counts each change of who Photos is for, so an older one that finishes late is ignored.
    @State private var photosTurn = 0
    /// The account whose space is open, and its own settings.
    @State private var followedAccount: String?
    /// Whose alarms still ring after their session lapsed here.
    @State private var lapsedAccount: String?
    @State private var followedUsername: String?
    @State private var closingContent = false
    @State private var accountDefaults = ContentSetup.defaults()
    /// Each module's refresher, which `AppRefresh` reaches through the registry.
    @State private var refreshers = ModuleRefreshers()
    @State private var registry: ModuleRegistry?
    @State private var syncAreas: [any SyncArea] = []
    @State private var contentProblem: ContentProblem?
    @State private var contentKeys: DeviceContentKeys
    @State private var account: AccountModel?
    @State private var activity = AccountActivity()
    @State private var showingAccount = false
    /// Account opens on its recovery key page, from Home's reminder.
    @State private var showingRecoveryKey = false
    /// The recovery key page, over Home, on a phone that iCloud Keychain hasn't brought the key to.
    @State private var askingForKey = false
    @State private var showingActivity = false
    @State private var activityTarget: NotificationTarget?
    @State private var moduleAfterAccount: ModuleID?
    @State private var showingSearch = false
    /// Preserved across opening a search hit and returning, reset on sign-out/account switch (Stage 3 carry).
    @State private var searchModel: SearchModel?
    /// Home group invitations dismissed from the Home notice slot (still pending in `+` menu, HOME-12).
    @State private var dismissedGroupInvites: Set<String> = []
    #if DEBUG
    @State private var debugAccountRoute: String?
    #endif
    /// Tile frames captured from the living Home grid so `ModuleOpenContainer` grows from the tapped tile.
    @State private var tileFrames: [String: CGRect] = [:]
    /// Encrypted per-account snapshot store created on content open and wiped on sign-out (Ruling A1).
    @State private var snapshotStore: SavedSnapshotStore?
    /// Decrypted in-memory Home glance snapshot loaded off the main thread for instant opening.
    @State private var homeSnapshot: HomeSnapshot?
    /// Live encrypted saved copies applied directly into each real model on open.
    @State private var readerSnapshot: ReaderSnapshot?
    @State private var messagesSnapshot: MessagesSnapshot?
    @State private var tasksSnapshot: TasksSnapshot?
    @State private var calendarSnapshot: CalendarSnapshot?
    @State private var callsListOverride: CallsListState?
    #if DEBUG
    @State private var taskSample: TasksSample?
    @State private var requestedDebugLaunch = DebugScreenLaunch.parse()
    // Use the isolated sample launch path for saved-state pictures, including its
    // account, background-job and snapshot-write guards.
    private var debugLaunch: DebugScreenLaunch? {
        guard let request = requestedDebugLaunch else { return nil }
        let savedMessages = request.screen == "messages" && (request.state == .failed || request.state == .offline)
        let callsFixture = request.module == .calls && CallsListState.fixture(request.state.rawValue) != nil
        let mailFixture = request.module == .mail && [.empty, .loading, .failed, .offline].contains(request.state)
        let peopleFixture = request.module == .contacts && [.empty, .loading, .failed, .offline].contains(request.state)
        let docsFixture = request.module == .groups && (request.scrollPosition == "gdocs" || request.scrollPosition == "access") && request.state != .normal
        let readerFixture = request.module == .reader && (ReaderModel.bookRoutes.contains(request.scrollPosition ?? "") || ReaderModel.journalRoutes.contains(request.scrollPosition ?? ""))
            && request.state != .sample
        let socialFixture = request.state != .normal && (request.module == .social || request.screen == "activity"
            || (request.screen == "notifications" && ["lock", "m-ntf2"].contains(request.scrollPosition ?? "")))
        let calendarFixture = request.module == .calendar && request.scrollPosition != nil && [.empty, .loading, .failed, .offline].contains(request.state)
        let frontFixture = [ModuleID.weather, .hiking, .health, .news, .web, .ai].contains { $0 == request.module }
            && [.empty, .loading, .failed, .offline].contains(request.state)
        let keptFixture = DebugSavedState(module: request.module?.rawValue ?? "", state: request.state.rawValue) != nil
        guard frontFixture || keptFixture || calendarFixture || (request.module == .tasks && request.state != .normal) || readerFixture || docsFixture || socialFixture || documentPage != nil || savedMessages || callsFixture || mailFixture || peopleFixture else { return request }
        return DebugScreenLaunch(screen: request.screen, state: .sample,
                                 scrollPosition: request.scrollPosition, facesPath: request.facesPath)
    }
    @State private var debugDocument: GroupsModel?
    private struct DebugDocumentSheet: Identifiable {
        let id: String
        let model: GroupsModel
    }
    @State private var debugDocumentSheet: DebugDocumentSheet?
    private var documentPage: String? {
        guard let request = requestedDebugLaunch, request.module == .groups,
              request.state != .normal, let page = request.scrollPosition,
              ["gfile", "comments", "m-comment", "gmarks", "gread"].contains(page) else { return nil }
        return page
    }
    @State private var debugApplied = false
    @State private var showingContactsSettingsDebug = false
    @State private var showingNotificationsDebug = false
    @State private var showingReportDebug = false
    @State private var showingHandoverDebug = false
    @State private var groupPageDebug: DebugGroupPage?
    fileprivate struct DebugGroupPage: Identifiable { let id: String }
    #endif
    /// True when a Home refresh failed, shown as an inline recovery card above saved tiles.
    @State private var homeRefreshFailed = false
    /// Shown once when an alert target ended with `.gone(words)`.
    @State private var alertGoneNotice: String?
    /// Someone's profile, opened from their link.
    @State private var linkedProfile: LinkedProfile?
    /// A date mention that was tapped, waiting for "Remind me" or "Show in Calendar".
    @State private var mentionedDate: Mention?
    @State private var reminderProblem: String?
    @State private var mentionShelf = MentionShelf()
    /// Ask Totality sheet triggered from inside a module (or focused on one item).
    @State private var askTarget: AskTotalityTarget?
    // What the home page's button chose, until the app restarts or the default changes.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var systemOpenURL
    /// The branded screen while the session is restored and each module opens what it has saved.
    @State private var launching = true
    @State private var bringingThingsOver = false
    @State private var homeSnapshotRead: Task<Void, Never>?
    @State private var snapshotRead: Task<Void, Never>?
    @State private var launchSetupTask: Task<Void, Never>?
    @State private var syncReadyTask: Task<Void, Never>?
    @State private var loggedHomeAppeared = false
    @State private var homeSnapshotCoordinator: HomeSnapshotCoordinator<HomeSnapshot>?
    /// Counts each launch screen, so a later launch overrides an earlier one.
    @State private var launchTurn = 0
    private static let launchLog = Logger(subsystem: "app.totality.client", category: "launch")

    static func launchMark(_ step: String) {
        let ms = AppLaunchClock.elapsedMilliseconds()
        launchLog.notice("\(step, privacy: .public) (+\(ms, privacy: .public)ms)")
    }

    init() {
        let keys = DeviceContentKeys()
        _contentKeys = State(initialValue: keys)
        let account = AccountSetup.makeModel(content: keys)
        _account = State(initialValue: account)
        if let storage = StorageSetup.makeModel() {
            account?.storage = storage
            AppRefresh.shared.extras["storage"] = { await storage.refresh() }
        }
        let wiring = MailWiring()
        // A mailbox's key can never be replaced, so it's published only from a device whose key is the
        // signed-in account's and has joined the key backup.
        wiring.canPublish = { [backup = account?.backup] account in
            guard let backup, await backup.deviceCanSync() else { return false }
            return await backup.deviceOwner() == account
        }
        _mailWiring = State(initialValue: wiring)
        let messages = AccountSetup.makeMessages()
        messages.blockList = AppBlockList(messages: messages)
        _messages = State(initialValue: messages)
        AppRefresh.shared.beforeBackground = {
            await (messages.connectedService as? MatrixMessagesService)?.startSync()
        }
        AppRefresh.shared.afterBackground = {
            #if os(iOS)
            guard UIApplication.shared.applicationState != .active else { return }
            await messages.pauseSync()
            // Opened meanwhile, so the return to the app found the sync still running and left it alone.
            if UIApplication.shared.applicationState == .active { await messages.wakeSync() }
            #else
            await messages.pauseSync()
            #endif
        }
        let mail = MailAccountModel { wiring.makeStore(account: $0) }
        (messages.blockList as? AppBlockList)?.mail = mail
        _mail = State(initialValue: mail)
        Self.launchMark("app init done")
    }

    private var launchAndSignIn: some View {
        ZStack {
            if account?.showsSignInPage == true || (account?.showsSetupWelcome == true && !showingAccount) {
                if let account { SignInPage(model: account, hasInvite: heldInvite.url != nil).transition(.opacity) }
            } else {
                screens
            }
            if launching {
                LaunchView(showsProgress: bringingThingsOver)
                    .transition(.opacity)
                    .zIndex(1)
            }
            #if DEBUG
            if debugLaunch?.screen == "launch" {
                LaunchView(showsProgress: true)
                    .zIndex(2)
            }
            #endif
        }
        .motion(Motion.smooth, value: account?.showsSignInPage)
        .onChange(of: activityContext, initial: true) { activity.update(activityContext) }
        // The reading and listening times tick only while one of them is going on.
        .task(id: activityContext.reading || activityContext.listening) {
            guard activityContext.reading || activityContext.listening else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                activity.update(activityContext)
            }
        }
        .task {
            connectSharedContent()
            contentKeys.willMove = {
                await closeContent(keepPendingForOwner: contentSession?.owner ?? followedAccount)
            }
            contentKeys.didMove = { account?.sync?.resume() }
            watchAccountChanges()
            #if DEBUG
            if debugLaunch?.state == .sample {
                await launch()
                return
            }
            #endif
            // launch() waits for unlock once, restores the session once, and reveals Home as soon as
            // the signed-in account's HomeSnapshot is read (Closing item 28).
            await launch()
            Task { await account?.checkSession() }
            // Beside the refresh, which mostly doesn't need it.
            Task { await settleAccount() }
            await refreshAhead()
            await syncWhenConnected()
        }
        // Signing in on the sign-in page opens Home already filled in, as launching does. Signing in from
        // the Account sheet is followed when the sheet closes.
        .onChange(of: isSignedIn) { wasSignedIn, signedIn in
            guard signedIn, !wasSignedIn, !showingAccount, !launching else { return }
            Task { await openAfterSignIn() }
        }
        // Signing out brings the sign-in page back, with nothing of the account left open over it.
        .onChange(of: account?.showsSignInPage) {
            guard account?.showsSignInPage == true else { return }
            showingAccount = false
            askingForKey = false
            showingSearch = false
            searchModel?.reset()
            searchModel = nil
            dismissedGroupInvites = []
            quickAddingTask = false
            showingOutbox = false
            pendingCreate = nil
            newTaskRequest = nil
            linkedProfile = nil
            clearContentPresentations()
            open = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: AppUnits.changedNotification)) { _ in
            weather?.units = WeatherUnits.stored(in: accountDefaults)
            health?.units = HealthUnits.stored(in: accountDefaults)
            hiking?.units = HikeUnits.stored(in: accountDefaults)
        }
    }

    /// Split into smaller view expressions to keep type-checking time down.
    var body: some View {
        notificationRoutingBody
        .onChange(of: hiking != nil) { deliverGPX() }
        .onChange(of: contentSession != nil && !launching) { deliverWidgetLink() }
        .onChange(of: isSignedIn) {
            deliverGPX()
        }
        // Not on signing in alone: the account's space is still closed then, and opening it starts Groups afresh.
        .onChange(of: linksCanOpen) { deliverHeldLinks() }
        .onChange(of: currentHomeSnapshotContent) { _, content in
            guard !launching, let content else { return }
            scheduleHomeSnapshotSave(content)
        }
        .onChange(of: ObjectIdentifier(mail.current)) { Task { await warmMailForHome() } }
        .onOpenURL(perform: openURL)
        .modifier(PublicGroupsPresenter(join: openURL))
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            guard let url = activity.webpageURL else { return }
            openURL(url)
        }
    }

    /// Calendar's sheets that other modules ask for (an invite, a chat message, an email, a weather place)
    /// and a file that didn't open. The module that asked is on top, so they come up over it.
    private func handoffSheets(_ content: some View, isTop: Bool) -> some View {
        content
            .sheet(item: Binding(get: { isTop ? calendarPresentation : nil }, set: { calendarPresentation = $0 })) { request in
                calendarSheet(request)
            }
            .alert("Couldn’t open this file", isPresented: Binding(get: { isTop && gpxNotice != nil }, set: { if !$0 { gpxNotice = nil } })) {
                Button("OK", role: .cancel) { gpxNotice = nil }
            } message: {
                Text(gpxNotice ?? "")
            }
    }

    private var notificationRoutingBody: some View {
        watchedBody
        #if os(iOS)
        // Wait for Launch and sign-in to settle before resolving alert taps through AlertRouter.
        .onChange(of: NotificationHub.shared.routingRevision, initial: true) { openRequestedNotificationIfReady() }
        .onChange(of: launching) { openRequestedNotificationIfReady() }
        .onChange(of: contentSession) { openRequestedNotificationIfReady() }
        .onChange(of: AlertRouter.shared.goneNotice) { _, notice in
            guard let notice else { return }
            alertGoneNotice = AlertRouter.shared.takeGoneNotice()
        }
        .alert("Alert", isPresented: Binding(
            get: { alertGoneNotice != nil },
            set: { if !$0 { alertGoneNotice = nil } }
        )) {
            Button("OK", role: .cancel) { alertGoneNotice = nil }
        } message: {
            Text(alertGoneNotice ?? "")
        }
        #endif
        .environment(\.isOffline, effectiveIsOffline)
    }

    private var effectiveIsOffline: Bool {
        #if DEBUG
        if requestedDebugLaunch?.state == .offline { return true }
        #endif
        return NetworkMonitor.shared.isOffline
    }

    /// The @ picker's suggestions, what a tapped mention does, and the choice a tapped date offers.
    private var mentionsBody: some View {
        launchAndSignIn
            .environment(\.mentionSuggestions, mentionSuggestions)
            .environment(\.openMention, mentionOpener)
            .environment(\.peopleFaces, messages.people)
            .environment(\.personCard, lentPersonCard)
            .environment(\.mentionSharing, mentionSharing)
            // A mention tapped in any module's text (notes, comments) opens here. Chats handle their own.
            .environment(\.openURL, OpenURLAction { url in
                guard let mention = Mention(url: url), contentSession != nil else { return .systemAction }
                openMention(mention)
                return .handled
            })

    }

    private var mentionOpener: (@MainActor (Mention) -> Void)? {
        guard contentSession != nil else { return nil }
        return { mention in openMention(mention) }
    }

    @ViewBuilder private var dateMentionActions: some View {
        if case .date(let year, let month, let day, let label)? = mentionedDate {
            if tasks != nil, Self.reminderTime(year: year, month: month, day: day, now: Date()) != nil {
                Button("Remind me that day") { remindMe(year: year, month: month, day: day, label: label) }
            }
            if calendar != nil {
                Button("Show in Calendar") {
                    // A request, so it's applied after Calendar opens rather than reset to today.
                    calendar?.request(.day(CalendarDay(year: year, month: month, day: day)))
                    bringUp(.calendar)
                }
            }
        }
    }

    private var dateMentionShown: Binding<Bool> {
        Binding(get: { mentionedDate != nil }, set: { if !$0 { mentionedDate = nil } })
    }

    private var calendarConnectionsBody: some View {
        mentionsBody
            .environment(\.calendarHandoffs, calendarHandoffs)
            .environment(\.calendarAlertsEditor, calendarAlertsEditor)
            .environment(\.calendarCalls, calendarCalls)
            .onChange(of: ObjectIdentifier(mail.current)) {
                if case .email = calendarPresentation?.content { calendarPresentation = nil }
            }
    }

    private var calendarAlertsEditor: CalendarAlertsEditor? {
        guard let calendar else { return nil }
        return { onDone in AnyView(DefaultAlertsSheet(model: calendar, onDone: onDone)) }
    }

    private var calendarHandoffs: CalendarHandoffs {
        guard let session = contentSession else { return CalendarHandoffs() }
        return CalendarHandoffs(
            reviewInvite: { data, sender in
                guard contentSession == session, open == .mail || open == .messages, calendar != nil,
                      calendarPresentation == nil else { return false }
                calendarPresentation = CalendarPresentation(content: .invite(data, sender))
                return true
            },
            draftAppointment: { text, source in
                guard contentSession == session, open == .messages, calendar != nil, calendarPresentation == nil,
                      messages.hasConversation(source.chatID) == true else { return false }
                calendarPresentation = CalendarPresentation(content: .appointment(text, source))
                return true
            },
            openAppointmentSource: { source in
                guard contentSession == session, open == .calendar, messages.requestAppointmentSource(source) else { return false }
                bringUp(.messages)
                return true
            },
            openMail: { ref in
                guard contentSession == session, open == .calendar else { return "Mail isn’t available right now." }
                let target = NotificationTarget(module: .mail, kind: "message", item: ref.id.uuidString, event: ref.id.uuidString)
                switch await mail.current.open(target, request: UUID()) {
                case .opened:
                    bringUp(.mail)
                    return nil
                case .gone: return "This mail is gone"
                default: return "Mail isn’t available right now."
                }
            },
            composeEventEmail: { draft in
                guard contentSession == session, open == .calendar, calendarPresentation == nil else { return false }
                calendarPresentation = CalendarPresentation(content: .email(draft, mail.current))
                return true
            },
            chooseWeatherPlace: {
                guard contentSession == session, open == .calendar, calendarPresentation == nil, let weather else { return }
                calendarPresentation = CalendarPresentation(content: .weatherPlaces(weather))
            },
            freeTimeShares: {
                guard contentSession == session else { return [] }
                return groups?.agentGrants.map { FreeTimeShare(id: $0.group, name: $0.groupName) } ?? []
            },
            stopSharingFreeTime: { room in
                guard contentSession == session else { return }
                groups?.revokeGrant(room)
            }
        )
    }

    @ViewBuilder private func calendarSheet(_ request: CalendarPresentation) -> some View {
        switch request.content {
        case .invite(let data, let sender):
            if let calendar {
                CalendarInviteSheet(data: data, sender: sender, model: calendar, onClose: { calendarPresentation = nil }, onOpen: { entry in
                    guard self.calendar === calendar, calendarPresentation?.id == request.id else { return }
                    calendarPresentation = nil
                    calendar.request(.entry(entry))
                    bringUp(.calendar)
                })
            }
        case .appointment(let text, let source):
            if let calendar {
                CalendarAppointmentSheet(model: calendar, text: text, source: source) { calendarPresentation = nil }
            }
        case .weatherPlaces(let model):
            if weather === model {
                PlacesSheet(model: model, onPick: { id in
                    guard weather === model, calendarPresentation?.id == request.id else { return }
                    model.requestedPlace = id
                    calendarPresentation = nil
                    bringUp(.weather)
                    Task { await model.checkSavedPlace(id) }
                }, onDone: { calendarPresentation = nil })
                .task { if model.phase == .loading { await model.load() } }
            }
        case .email(let draft, let mailbox):
            if mail.current === mailbox {
                EventMailComposeSheet(draft: draft, model: mailbox) { calendarPresentation = nil }
            }
        }
    }

    private var calendarCalls: CalendarCalls? {
        #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
        guard let session = contentSession else { return nil }
        var revision = Hasher()
        revision.combine(messages.sharedContentRevision)
        revision.combine(messages.blockedPeople)
        revision.combine(voiceService.map(ObjectIdentifier.init))
        revision.combine(voiceChats.map(\.id))
        return CalendarCalls(
            revision: revision.finalize(),
            chats: {
                guard contentSession == session, open == .calendar else { return [] }
                guard let service = voiceService else {
                    if case .failed = messages.phase { throw MessagesError.failed("Couldn’t check your 1:1 chats.") }
                    if messages.phase == .loading { throw MessagesError.failed("Messages is still connecting.") }
                    return []
                }
                var choices: [CalendarCallChat] = []
                var failed = false
                for chat in voiceChats {
                    guard !Task.isCancelled, contentSession == session, voiceService === service, open == .calendar else { return [] }
                    switch await voiceCalls.calendarEligibility(chat, service: service) {
                    case .eligible(let choice):
                        let photo = chat.otherPerson.flatMap { messages.people.profile(ofMatrixID: $0)?.photo }
                        choices.append(CalendarCallChat(id: choice.id, name: choice.name, handle: choice.handle, photo: photo))
                    case .unavailable, .busy: break
                    case .failed: failed = true
                    }
                }
                guard contentSession == session, voiceService === service, open == .calendar else { return [] }
                if failed && choices.isEmpty { throw MessagesError.failed("Couldn’t check your 1:1 chats.") }
                return choices
            },
            check: { id in
                guard contentSession == session, open == .calendar else { return .unavailable }
                guard let service = voiceService else {
                    if case .failed = messages.phase { return .failed }
                    if messages.phase == .loading { return .failed }
                    return .unavailable
                }
                guard let chat = voiceChats.first(where: { $0.id == id }) else { return .unavailable }
                let result = await voiceCalls.calendarEligibility(chat, service: service)
                return contentSession == session && voiceService === service && open == .calendar ? result : .unavailable
            },
            dial: { occurrenceID, id in
                guard contentSession == session, open == .calendar, let calendar, let service = voiceService,
                      let chat = voiceChats.first(where: { $0.id == id }) else { return .unavailable }
                return await voiceCalls.dialFromCalendar(chat, service: service) {
                    guard !Task.isCancelled, contentSession == session, self.calendar === calendar,
                          voiceService === service, open == .calendar,
                          await calendar.currentlyLinksCall(occurrenceID: occurrenceID, roomID: id) else { return false }
                    return !Task.isCancelled && contentSession == session && self.calendar === calendar
                        && voiceService === service && open == .calendar
                }
            }
        )
        #else
        return nil
        #endif
    }

    private var watchedBody: some View {
        calendarConnectionsBody
        #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
        .environment(\.startVoiceCall, voiceService == nil ? nil : dialVoiceChat)
        .environment(\.chatGroupInvites, chatGroupInvites)
        .task(id: voiceWatchKey) {
            await voiceCalls.watch(voiceService, chats: voiceChats, blocked: messages.blockedPeople)
        }
        .environment(\.chatCalls, chatCallRows)
        // A call tapped in the Phone app's Recents.
        .onContinueUserActivity("INStartCallIntent") { activity in
            guard let handle = CallRinger.handle(in: activity),
                  let chat = voiceChats.first(where: { $0.otherPerson.map(MessagesUsername.display) == handle }) else { return }
            dialVoiceChat(chat.id)
        }
        // People keeps each finished call and calls back through the same chat.
        .task(id: PeopleCallsKey(contacts: contacts.map(ObjectIdentifier.init), owner: followedAccount, canCall: voiceService != nil)) {
            guard let contacts, let owner = followedAccount, owner == SignedInAccount.shared.id else {
                messages.callHistoryLookup = nil
                messages.openCallHistory = nil
                return voiceCalls.keepCalls(for: nil, save: nil)
            }
            contacts.canCall = voiceService != nil
            contacts.onCallBack = { [dialVoiceChat] call in dialVoiceChat(call.room) }
            contacts.onSeeAllCalls = { bringUp(.calls) }
            messages.callHistoryLookup = { [weak contacts] room, callID in
                guard owner == SignedInAccount.shared.id, let uuid = UUID(uuidString: callID), let contacts else { return false }
                return contacts.calls.contains(where: { $0.id == uuid && $0.room == room })
            }
            messages.openCallHistory = { callID in
                guard let uuid = UUID(uuidString: callID) else { return }
                voiceCalls.highlightedCallID = uuid
            }
            if let config = AccountSetup.config, let tokenProvider = AccountSetup.searchToken {
                voiceCalls.configureRelay(endpoint: config.url.appending(path: "functions/v1/turn-credentials")) {
                    try? await tokenProvider()
                }
            }
            voiceCalls.keepCalls(for: owner) { [weak contacts] call in await contacts?.record(call) ?? false }
            if let target = AlertRouter.shared.current?.target, messages.targetsCallHistory(target) {
                await AlertRouter.shared.retry(module: .messages)
            }
        }
        .onChange(of: contacts?.calls) {
            guard let target = AlertRouter.shared.current?.target, messages.targetsCallHistory(target) else { return }
            Task { await AlertRouter.shared.retry(module: .messages) }
        }
        #endif
        .onChange(of: Outbox.shared.isOffline) { _, offline in
            if !offline {
                Task {
                    await messages.drainPosts()
                    await messages.drainFiles()
                    await social?.drainWaiting()
                    await groups?.drainWaiting()
                }
            }
        }
        // Every minute while Totality is in front, the modules fetch what's new, so opening one never waits.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            var next = ContinuousClock.now + AppRefresh.every
            while !Task.isCancelled {
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled else { return }
                await refreshAhead()
                // On the minute, however long that took; a beat it ran over is skipped.
                while next <= .now { next += AppRefresh.every }
            }
        }
        // Every module's photo chooser shows the Photos library first. Modules only see `PhotoChoosing`.
        .environment(\.photoChooser, photos)
        .environment(\.askThumbnail) { [photos] id in
            guard let id = UUID(uuidString: id) else { return nil }
            return await photos.thumbnail(of: id)
        }
        .onChange(of: ObjectIdentifier(photos), initial: true) {
            refreshers[.photos] = photos.refresher
        }
        .onAppear { AppRefresh.shared.removed = [] }
        .modifier(WidgetFollower(tasks: tasks, messages: messages, groups: groups, hiking: hiking))
        // The browser's blocking list is made ready once the app has been open and quiet for a while.
        .task(id: web.map { ObjectIdentifier($0) }) {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, scenePhase == .active else { return }
            web?.prepareBlockingAhead()
        }
        // The share sheet lists the channels these groups have, for this account only.
        .onChange(of: groups?.groups, initial: true) { _, groups in
            if let groups { ShareSetup.writeDirectory(groups) }
        }
        // The extension's account is named once Messages connects.
        #if canImport(MatrixRustSDK)
        .task(id: messages.connectedService.map { ObjectIdentifier($0) }) {
            guard let service = messages.connectedService as? MatrixMessagesService,
                  let owner = UUID(uuidString: service.account),
                  let device = service.registrationDeviceID else { return }
            try? await AccountSetup.bindMessagesDevice?(owner, device)
        }
        #endif
        .onChange(of: messages.phase == .ready) { _, ready in
            if ready, let groups = groups?.groups { ShareSetup.writeDirectory(groups) }
            if ready { (messages.blockList as? AppBlockList)?.catchUp() }
            #if os(iOS)
            // Left before it had connected, so there was nothing to pause then.
            if ready, UIApplication.shared.applicationState == .background { pauseMessagesBeforeSuspend() }
            #endif
        }
        .onChange(of: showingAccount) {
            if !showingAccount {
                showingRecoveryKey = false
                Task {
                    await followAccount()
                    if needsHomeAgain { await warmUp() }
                    askingForKey = false
                    await messages.checkAccount()
                    // The recovery key may have just been set up or entered.
                    await messages.settleKeys()
                    await account?.sync?.syncNow()
                }
            }
        }
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .active:
                // Before anything else: chats and groups can't be read while the message store is closed.
                Task {
                    await AppRefresh.shared.beforeBackground?()
                    if UIApplication.shared.applicationState != .background { groups?.cameBack() }
                }
                Task { await account?.checkSession() }
                Task {
                    await account?.restoreIfNeeded()
                    // Home is never left empty: content that couldn't open before opens now.
                    if needsHomeAgain { await warmUp() }
                    Task { await settleAccount() }
                    await takeSharedLinks()
                    await refreshAhead()
                    // Due Ask reviews and passed follow-up deadlines show up as cards.
                    await ai?.checkSchedules()
                    // Foregrounding while a snoozable AlarmKit alarm is ringing opens that alarm row (#9).
                    if await clock?.openAlertingAlarmIfNeeded() == true {
                        bringUp(.clock)
                    }
                    await account?.sync?.syncNow()
                    // Left again while that ran: the sync is paused by now and stays so.
                    #if os(iOS)
                    if UIApplication.shared.applicationState != .background { await messages.wakeSync() }
                    #else
                    await messages.wakeSync()
                    #endif
                    // An account whose Matrix address couldn't be made at sign-up gets another try.
                    await account?.setUpMessagesIfNeeded()
                }
            case .background:
                AppRefresh.shared.scheduleBackground()
                if let content = currentHomeSnapshotContent { scheduleHomeSnapshotSave(content) }
                Task { await homeSnapshotCoordinator?.flush() }
                #if os(iOS)
                // What was just read comes off the icon now, not at the next refresh.
                Task { await NotificationHub.shared.updateBadge() }
                #endif
                pauseMessagesBeforeSuspend()
                // Drive files opened lately wait to sync, so the server can't time each open.
                Task {
                    await reader?.drive?.publishOpened()
                    await reader?.publishPlaces()
                }
            default:
                break
            }
        }
        .onChange(of: open) {
            barHiddenBy = nil
            #if os(iOS)
            if open != nil { coverIsUp = true }
            #endif
            guard open == nil else { return }
            Task {
                await account?.restoreIfNeeded()
                await followAccount()
                await openContentForHome()
                if social == nil { await openSocialForHome() }
                await account?.sync?.syncNow()
                logLaunchState("closedModule")
            }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { updateKeyboard($0) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in dockedKeyboard = false }
        // Mail seen, going in or out, is what the icon's badge counts from.
        .onChange(of: open) { old, new in
            // Leaving Messages also clears alerts for the chats just read.
            if old == .messages { Task { await NotificationHub.shared.updateBadge() } }
            guard old == .mail || new == .mail else { return }
            MailBadge.shared.markSeen()
            Task { await NotificationHub.shared.updateBadge() }
        }
        #endif
    }

    /// Routes incoming files and links to the module that opens them.
    private func openURL(_ url: URL) {
        if let link = WidgetLink(url) {
            guard isSignedIn, !launching, contentSession != nil else {
                launchWidgetLink = link
                return
            }
            launchWidgetLink = nil
            switch link {
            case .open(let module, let item):
                if module == .groups, let item, groups?.group(item) != nil {
                    open = nil
                    homeGroup = item
                } else {
                    bringUp(module)
                }
            case .newTask(let list):
                open = nil
                newTaskRequest = NewTaskRequest(title: "", list: list)
            }
            return
        }
        if url.host == InviteLink.host {
            deliverInviteURL(url)
            return
        }
        if url.scheme == "totality", url.host == GroupDocLink.host {
            if !linksCanOpen {
                launchDocURL = url
                return
            }
            deliverDocURL(url)
            return
        }
        if url.scheme == "totality", url.host == "forum" {
            if let room = groups?.openForum(url) {
                open = nil
                homeGroup = room
            } else {
                homeChatNotice = "That forum isn't available yet. Open Groups and try again."
            }
            return
        }
        if SharePolicy.publicPostID(in: url) != nil {
            if launching {
                launchPostURL = url
                return
            }
            if !openPublicPostLink(url) { systemOpenURL(url) }
            return
        }
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if ext == "gpx" {
                if launching {
                    launchGPXURL = url
                    return
                }
                guard let pending = PendingGPXImport(file: url, session: contentSession) else {
                    gpxNotice = "Open Hiking after signing in, then choose the GPX file again."
                    return
                }
                pendingGPX = pending
                deliverGPX()
                return
            }
            if ["pdf", "epub", "txt", "md", "markdown"].contains(ext) {
                prepareContent()
                bringUp(.reader)
                if let reader {
                    Task { await reader.importFiles([url]) }
                }
                return
            }
            if ext == "vcf" {
                prepareContent()
                bringUp(.contacts)
                if let contacts {
                    contacts.readFile(url)
                }
                return
            }
            gpxNotice = GPXError.notGPX.detail
            return
        }
        if let username = ProfileLink.username(in: url) { linkedProfile = LinkedProfile(username: username) }
    }

    /// Signed in, done launching, and still missing open content: something stopped it opening, such as
    /// a locked phone or interrupted load, so coming to the front tries again, as closing a module would.
    private var needsHomeAgain: Bool {
        isSignedIn && !launching && (reader == nil || hasUnloadedHomeContent) && !contentKeys.isMoving && ProtectedDataGate.system.canRead
    }

    private var hasUnloadedHomeContent: Bool {
        reader?.phase == .loading
            || calendar?.phase == .loading
            || tasks?.phase == .loading
            || weather?.phase == .loading
            || clock?.phase == .loading
            || contacts?.phase == .loading
            || hiking?.phase == .loading
            || health?.phase == .loading
            || social == nil
    }

    private var isSignedIn: Bool {
        if case .signedIn = account?.phase { true } else { false }
    }

    /// Reveals Home as soon as the signed-in account's HomeSnapshot is read (or immediately with quiet tiles
    /// when there is no snapshot yet). Every other setup and module load runs behind it (Closing item 28).
    private func launch(afterSignIn: Bool = false) async {
        launchTurn += 1
        let turn = launchTurn
        bringingThingsOver = false
        launching = true
        #if DEBUG
        if let debugLaunch, debugLaunch.state == .sample {
            prepareContent(tellOwner: false)
            applyDebugState(debugLaunch)
            if turn == launchTurn { endLaunch() }
            return
        }
        #endif
        await ProtectedDataGate.system.waitUntilAvailable()
        if afterSignIn { await account?.waitForSignIn() }
        await account?.restoreIfNeeded()
        Self.launchMark("session restored")
        guard turn == launchTurn else { return }
        guard isSignedIn else {
            endLaunch()
            return
        }
        // Start reading the saved HomeSnapshot off the main actor as soon as the account ID is known (Closing 47).
        let earlyAccountID = await AccountSetup.accountID?()
        let earlySnapshotTask: Task<HomeSnapshot?, Never>? = earlyAccountID.map { id in
            Task.detached(priority: .userInitiated) {
                await ContentSetup.existingHomeSnapshot(for: id)
            }
        }
        await followAccount(loadPhotos: false, loadContent: false, deferNonHomeWork: true)
        Self.launchMark("account followed")
        guard turn == launchTurn else {
            earlySnapshotTask?.cancel()
            return
        }
        guard isSignedIn else {
            earlySnapshotTask?.cancel()
            endLaunch()
            return
        }
        let session = contentSession
        let accountID = followedAccount
        await FirstContent.open(
            afterSignIn: afterSignIn,
            readSnapshot: {
                if let earlyAccountID, earlyAccountID == accountID, SignedInAccount.shared.id == earlyAccountID,
                   let early = await earlySnapshotTask?.value,
                   turn == launchTurn, session == contentSession, isSignedIn {
                    self.homeSnapshot = early
                    Self.launchMark("snapshot read")
                    return true
                }
                Self.launchMark("snapshot read")
                return homeSnapshot != nil
            },
            isCurrent: { turn == launchTurn && session == contentSession && isSignedIn },
            isTurnCurrent: { turn == launchTurn },
            onImporting: { bringingThingsOver = true },
            revealHome: { endLaunch() },
            makeTileJobs: {
                if reader == nil { prepareContent(tellOwner: false) }
                return startBackgroundHomeJobs(accountID: accountID, session: session, turn: turn)
            },
            runAccountSetup: { startJobs in
                await runDeferredLaunchWork(accountID: accountID, session: session, turn: turn, startJobs: startJobs)
            },
            onBackgroundSetup: { task in
                launchSetupTask = task
            },
            cap: LaunchView.limit
        )
    }

    private func syncWhenConnected() async {
        await launchSetupTask?.value
        await syncReadyTask?.value
        await account?.sync?.syncNow()
    }

    /// Finishes whatever a slow connection left undone: the recovery key, and signing out everywhere else after a
    /// password reset. Nothing here asks for anything.
    private func settleAccount() async {
        guard isSignedIn, let account else { return }
        await account.finishPasswordReset()
        guard let backup = account.backup else { return }
        let before = backup.phase
        await backup.settle()
        guard backup.phase != before, case .ready = backup.phase else { return }
        await messages.settleKeys()
    }

    /// After signing in on the sign-in page: the launch screen while the account's space opens, then Home. The
    /// recovery key is made or found by itself, so only two cases ask: a phone iCloud Keychain hasn't brought the
    /// key to, and one that already holds content that may be someone else's, which Account settles.
    private func openAfterSignIn() async {
        // The device is claimed for the account before it's settled, never the other way round.
        await launch(afterSignIn: true)
        await messages.checkAccount()
        await messages.settleKeys()
        if let backup = account?.backup {
            await backup.load()
            switch backup.phase {
            case .needsKey:
                if isSignedIn { askingForKey = true }
            case .confirmingOwnership, .otherAccount:
                if isSignedIn { showingAccount = true }
            default:
                break
            }
        }
        await account?.finishPasswordReset()
        await refreshAhead()
        await syncWhenConnected()
    }

    /// The page went, with a key or without one.
    private func finishAskingForKey() {
        askingForKey = false
        Task {
            await messages.settleKeys()
            await refreshAhead()
            await syncWhenConnected()
        }
    }

    /// Launch and Home timings for Instruments (Points of Interest), to compare on a phone before and after.
    private static let launchTiming = OSSignposter(subsystem: "app.totality", category: "Launch")

    private func endLaunch() {
        guard launching else { return }
        withMotion(Motion.smooth) { launching = false }
        Self.launchTiming.emitEvent("Home shown")
        Self.launchMark("Home shown")
        if let launchGPXURL {
            self.launchGPXURL = nil
            openURL(launchGPXURL)
        }
        if let launchPostURL {
            self.launchPostURL = nil
            openURL(launchPostURL)
        }
        deliverHeldLinks()
    }

    private func deliverWidgetLink() {
        guard let link = launchWidgetLink, isSignedIn, !launching, contentSession != nil else { return }
        launchWidgetLink = nil
        switch link {
        case .open(let module, let item): openURL(Self.widgetURL(module, item: item))
        case .newTask(let list):
            open = nil
            newTaskRequest = NewTaskRequest(title: "", list: list)
        }
    }

    private static func widgetURL(_ module: ModuleID, item: String?) -> URL {
        var parts = URLComponents()
        parts.scheme = "totality"
        parts.host = "open"
        parts.path = "/" + module.rawValue
        if let item { parts.queryItems = [URLQueryItem(name: "item", value: item)] }
        return parts.url ?? URL(string: "totality://open/tasks")!
    }

    /// Opens a private group-doc link once signed in, making Groups first if it isn't open yet.
    private func deliverDocURL(_ url: URL) {
        launchDocURL = nil
        if groups == nil { groups = makeGroups() }
        let session = contentSession
        Task { @MainActor in
            guard let room = await groups?.openDocLink(url) else {
                if session == contentSession { homeChatNotice = "That document isn't available to you." }
                return
            }
            guard session == contentSession else { return }
            open = nil
            homeGroup = room
        }
    }

    /// The account's own space is open and built, so what's handed to Groups now stays with it.
    private var linksCanOpen: Bool { !launching && contentSession != nil && reader != nil }

    private func deliverHeldLinks() {
        guard linksCanOpen else { return }
        if let url = heldInvite.take(ready: true) { showInvite(url) }
        if let launchDocURL { deliverDocURL(launchDocURL) }
    }

    private func deliverInviteURL(_ url: URL) {
        if let url = heldInvite.open(url, ready: linksCanOpen) { showInvite(url) }
    }

    private func showInvite(_ url: URL) {
        if groups == nil { groups = makeGroups() }
        open = nil
        homeGroup = nil
        groups?.incomingInviteURL = url
    }

    /// Re-warms Home after returning from Account or sign-in.
    private func warmUp() async {
        await followAccount(loadPhotos: false, loadContent: false, deferNonHomeWork: true)
        guard isSignedIn else { return }
        let turn = launchTurn
        let session = contentSession
        await homeSnapshotRead?.value
        guard turn == launchTurn, session == contentSession, isSignedIn else { return }
        await runDeferredLaunchWork(accountID: followedAccount, session: session, turn: turn)
    }

    /// Non-critical setup and per-tile reads/refreshes run independently behind the already-visible Home.
    /// On first sign-in (`startJobs: false`), tile jobs already started during the capped import wait, and
    /// device settling + `connectSync()` run synchronously before `openAfterSignIn()` asks to sync.
    private func runDeferredLaunchWork(accountID: String?, session: ContentSession?, turn: Int, startJobs: Bool = true) async {
        #if DEBUG
        if let state = debugLaunch?.state, state == .sample || state == .empty || state == .loading || state == .failed {
            return
        }
        #endif
        guard turn == launchTurn, session == contentSession, isSignedIn else { return }
        // Build module models only after Home has already been revealed from its saved snapshot (Closing 41, 47).
        if reader == nil { prepareContent(tellOwner: false) }
        if let accountID {
            SearchRecents.shared.open(owner: accountID)
            DatabaseAutomations.shared.open(owner: accountID)
            if let book = DatabaseAutomations.shared.rulesBook {
                Task { await DatabaseAutomations.shared.attachRulesBook(book) }
            }
        }
        wireAccountHooks()
        account?.startedNewAccount()
        #if os(iOS)
        if let owner = SignedInAccount.shared.id {
            NotificationHub.shared.activate(owner: owner)
            NotificationsSetup.connectMessages(messages)
        }
        #endif
        if startJobs {
            let ready = Task { @MainActor in
                await self.account?.backup?.settleDevice()
                guard turn == self.launchTurn, session == self.contentSession, self.isSignedIn else { return }
                self.connectSync()
            }
            syncReadyTask = ready
            let jobs = startBackgroundHomeJobs(accountID: accountID, session: session, turn: turn)
            for job in jobs {
                Task { @MainActor in await job() }
            }
        } else {
            let ready = Task { @MainActor in
                await self.account?.backup?.settleDevice()
                guard turn == self.launchTurn, session == self.contentSession, self.isSignedIn else { return }
                self.connectSync()
            }
            syncReadyTask = ready
            await ready.value
        }
        logLaunchState("warmUp.done")
    }

    private func startBackgroundHomeJobs(accountID: String?, session: ContentSession?, turn: Int) -> [@MainActor () async -> Void] {
        #if DEBUG
        if let state = debugLaunch?.state, state == .sample || state == .empty || state == .loading || state == .failed {
            return []
        }
        #endif
        guard reader != nil else { return [] }
        let openingClock = clock?.phase == .loading ? clock : nil
        let openingHealth = health?.phase == .loading ? health : nil
        var jobs: [@MainActor () async -> Void] = []
        jobs.append {
            guard turn == launchTurn, session == contentSession, isSignedIn else { return }
            await tellWhoIsHere(loadPhotos: false)
            guard turn == launchTurn, session == contentSession, isSignedIn else { return }
            Task { @MainActor in
                await mail.current.showStored()
                await warmMailForHome()
            }
            Task { @MainActor in
                await photos.showStoredForHome()
                if photos.phase == .loading { await photos.load() }
            }
        }
        jobs.append {
            guard weather?.phase == .loading else { return }
            await weather?.load()
        }
        jobs.append {
            guard hiking?.phase == .loading else { return }
            await hiking?.load()
        }
        jobs.append {
            guard music?.phase == .idle else { return }
            await music?.load()
        }
        jobs.append {
            await news?.load()
        }
        jobs.append {
            guard let openingHealth else { return }
            await openingHealth.loadStoredForHome()
            if openingHealth.phase == .ready { await openingHealth.refresh() }
        }
        jobs.append {
            guard let openingClock else { return }
            await openingClock.loadStoredForHome()
            await openingClock.resumeStoredAlarms()
        }
        jobs.append {
            await openContentForHome(loadPhotos: false, refreshSaved: true)
        }
        jobs.append {
            await messages.connect()
        }
        jobs.append {
            await openSocialForHome()
        }
        return jobs
    }

    private func logLaunchState(_ stage: String) {
        let accountPhase = switch account?.phase {
        case .loading: "loading"
        case .signedOut: "signedOut"
        case .signedIn: "signedIn"
        case nil: "nil"
        }
        let problem = contentProblem.map { "\($0)" } ?? "none"
        let hasReader = reader != nil
        let hasFollowed = followedAccount != nil
        let hasSocial = social != nil
        let mailReady = mail.current.phase == .ready
        let messagesReady = messages.phase == .ready
        let photosReady = photos.phase == .ready
        Self.launchLog.notice(
            "\(stage, privacy: .public): account=\(accountPhase, privacy: .public) followed=\(hasFollowed, privacy: .public) reader=\(hasReader, privacy: .public) problem=\(problem, privacy: .public) social=\(hasSocial, privacy: .public) mailReady=\(mailReady, privacy: .public) messagesReady=\(messagesReady, privacy: .public) photosReady=\(photosReady, privacy: .public)"
        )
    }

    /// Home, with the open module over it. On iPhone the module slides up as a cover and Home stays
    /// alive underneath, so going back lands where the person left it. The tile zoom was dropped
    /// (owner, 2026-11-18): iOS left stale snapshots of the module in Home's tiles after it closed.
    @ViewBuilder
    private var screens: some View {
        #if os(iOS)
        ZStack {
            rootSheets(withMiniPlayer(mainShell, inside: nil), presenter: nil)
                .onPreferenceChange(TileFramePreferenceKey.self) { frames in
                    tileFrames = frames
                }
                // Home stays alive under an open page, and VoiceOver would read on into it.
                .accessibilityHidden(open != nil)
            if let openModule = open {
                ModuleOpenContainer(
                    sourceRect: tileFrames[openModule.rawValue],
                    onDismiss: {
                        open = nil
                        coverIsUp = false
                        AlertRouter.shared.navigateManually()
                        if let next = audioModuleAfterDismiss {
                            audioModuleAfterDismiss = nil
                            bringUp(next)
                        }
                    }
                ) {
                    VStack(spacing: 0) {
                        if let req = AlertRouter.shared.current,
                           req.state == .arriving,
                           req.target.module == openModule || (openModule == .messages && req.target.module == .groups && req.target.kind == "part") {
                            stillArrivingBanner(req)
                                .padding(.horizontal, Space.s4)
                                .padding(.top, Space.s2)
                        }
                        rootSheets(withMiniPlayer(withModuleNavBar(module(openModule), module: openModule), inside: openModule), presenter: openModule)
                            .environment(\.homeLaunch, homeLaunch)
                    }
                    .background(Theme.current.bg.color.ignoresSafeArea())
                }
                .opacity(openModule == .contacts && contacts?.showsContactsSettings == true ? 0 : 1)
                .id(openModule)
                .zIndex(2)
            }
        }
        .onChange(of: open) { _, new in
            if new != nil { keyReminderDue = true }
            coverIsUp = new != nil
            if new == nil {
                if let next = audioModuleAfterDismiss {
                    audioModuleAfterDismiss = nil
                    bringUp(next)
                }
            }
        }
        .onChange(of: showingAccount) { _, shown in
            guard !shown else { return }
            #if DEBUG
            debugAccountRoute = nil
            #endif
            consumePendingAccountHandoff()
        }
        #else
        rootSheets(
            withMiniPlayer(
                ZStack {
                    if let open {
                        module(open)
                            #if DEBUG
                            .modifier(DebugSavedNotice(DebugSavedState.notice(
                                module: open.rawValue, state: requestedDebugLaunch?.state.rawValue ?? "")))
                            #endif
                            .environment(\.homeLaunch, homeLaunch).transition(.opacity)
                    } else {
                        home.transition(.opacity)
                    }
                }
                .motion(Motion.smooth, value: open),
                inside: open
            ),
            presenter: open
        )
        #endif
    }

    private var activityContext: AccountActivity.Context {
        let username: String?
        if case .signedIn(let name) = account?.phase {
            username = name
        } else {
            username = nil
        }
        return AccountActivity.Context(
            username: username,
            reading: scenePhase == .active && !launching && open == .reader && reader != nil
                && !showingAccount && !askingForKey && linkedProfile == nil && shareRequest == nil && askTarget == nil,
            listening: music?.isListening == true
        )
    }

    /// The music player and the progress box float above the bar. A page without the bar has only the player.
    private func withMiniPlayer(_ content: some View, inside module: ModuleID?) -> some View {
        Group {
            #if os(iOS)
            let hasBar = module.map { showsModuleBar($0) } ?? true
            content.environment(\.aboveBar, hasBar ? floating(inside: module) : nil)
                // A page without the bar, such as a chat, keeps what's playing at its foot.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !hasBar, let player = floating(inside: module) {
                        player.padding(.vertical, Space.s2).background(Backdrop())
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { miniPlayerHeight = $0 }
                    }
                }
            #else
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                floating(inside: module)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { miniPlayerHeight = $0 }
            }
            #endif
        }
        .alert("This article is no longer available.", isPresented: Binding(
            get: { open == module && showsUnavailableArticle },
            set: { if !$0 { showsUnavailableArticle = false } }
        )) {
            Button("OK", role: .cancel) {}
        }
    }

    private func floating(inside module: ModuleID?) -> AnyView? {
        let player = playerSummary(inside: module)
        let jobs = showsProgressBox(inside: module)
        guard player != nil || jobs else { return nil }
        return AnyView(HStack(spacing: Space.s2) {
            if player != nil {
                ReaderMiniPlayer(transport: audioFocus, listen: reader?.listen) { summary in
                    openPlayingItem(summary)
                }
            }
            if jobs {
                ProgressBox(jobs: ProgressJobs.shared, isCompact: player != nil || debugMusicBesideJobs) { openFinished($0) }
                    .frame(maxWidth: player == nil ? .infinity : nil, alignment: .trailing)
            }
        }
        .padding(.horizontal, Space.s4))
    }

    private func playerSummary(inside module: ModuleID?) -> NowPlayingSummary? {
        guard showsMiniPlayer, let summary = audioFocus.summary, needsMiniPlayer(summary, inside: module) else { return nil }
        return summary
    }

    /// Never over a page without the bar, such as a chat or a book: it's there again outside.
    private func showsProgressBox(inside module: ModuleID?) -> Bool {
        showsMiniPlayer && ProgressJobs.shared.hasShown && (module.map { showsModuleBar($0) } ?? true)
    }

    private var debugMusicBesideJobs: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("progress-music")
        #else
        return false
        #endif
    }

    private func openFinished(_ job: ProgressJob) {
        if job.module == .messages, let room = job.item { messages.requestedChat = room }
        // The group's folder, or the group when there's no doc to go to.
        if job.module == .groups, let room = job.item { return openRoom(room, .group) }
        openFromMiniPlayer(job.module)
    }

    /// A module shows its own playback. A voice message does only in its chat, so it's needed everywhere else.
    private func needsMiniPlayer(_ summary: NowPlayingSummary, inside module: ModuleID?) -> Bool {
        if summary.module == .messages { return !VoicePlaybackController.shared.hasControlsOnScreen }
        return (summary.source?.module ?? summary.module) != module
    }

    private func openPlayingItem(_ summary: NowPlayingSummary) {
        guard let session = contentSession else { return }
        if summary.module == .messages {
            guard let room = VoicePlaybackController.shared.activeRoom else { return }
            Task {
                let place = await messages.connectedService?.place(of: room) ?? .chat
                guard contentSession == session, VoicePlaybackController.shared.activeRoom == room else { return }
                if place == .groupChannel { return openRoom(room, place) }
                messages.requestedChat = room
                openFromMiniPlayer(.messages)
            }
            return
        }
        if let source = summary.source, source.module == .social {
            let presenter = open
            Task {
                let result = await openSocialSource(source, from: presenter, session: session) {
                    audioFocus.summary?.source == source
                }
                guard contentSession == session, open == presenter, audioFocus.summary?.source == source else { return }
                if result == .available { openFromMiniPlayer(.social) }
                else { showsUnavailableArticle = true }
            }
            return
        }
        if let source = summary.source, source.module == .news {
            openFromMiniPlayer(.news)
            return
        }
        if summary.module == .reader, let id = summary.itemID { reader?.requestedItem = id }
        openFromMiniPlayer(summary.module)
    }

    private func openFromMiniPlayer(_ module: ModuleID) {
        #if os(iOS)
        if open != nil, open != module {
            audioModuleAfterDismiss = module
            open = nil
            return
        }
        #endif
        bringUp(module)
    }

    private var showsMiniPlayer: Bool {
        #if os(iOS)
        !dockedKeyboard
        #else
        true
        #endif
    }

    #if os(iOS)
    private func updateKeyboard(_ notification: Notification) {
        guard let end = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        let frame = window.convert(end, from: window.screen.coordinateSpace)
        let covered = window.bounds.intersection(frame)
        dockedKeyboard = !covered.isNull && covered.height > window.safeAreaInsets.bottom
            && covered.width > 0
            && frame.maxY >= window.bounds.maxY - 1
    }
    #endif

    /// The reminder to copy the recovery key is ready a moment after Home is. It waits until Home has been
    /// left once, so nothing moves under a finger about to tap.
    @State private var keyReminderDue = false

    private var isBringingOver: Bool { account.map { AccountHomeNotices.isBringingOver($0) } ?? false }

    /// Strict single priority order so at most ONE notice occupies the Home slot (HOME-13).
    /// Priority: failed refresh -> still arriving alert -> group invites -> account notice -> offline line.
    private var homeNotices: AnyView? {
        let inviting = groups.flatMap { GroupInviteCards.shows($0, dismissed: dismissedGroupInvites) ? $0 : nil }
        let offline = effectiveIsOffline
        #if os(iOS)
        let arriving: AlertRouter.Request? = {
            guard let req = AlertRouter.shared.current, req.state == .arriving else { return nil }
            return req
        }()
        #else
        let arriving: AlertRouter.Request? = nil
        #endif
        let hasThings = !(tasks?.tasks.isEmpty ?? true) || !(reader?.library.items.isEmpty ?? true) || !messages.chats.isEmpty
        let telling: AccountModel? = {
            #if DEBUG
            if debugLaunch?.state == .sample { return nil }
            #endif
            guard isSignedIn, let account, keyReminderDue || isBringingOver else { return nil }
            return AccountHomeNotices.shows(account, hasSomethingToLose: hasThings) ? account : nil
        }()
        let failed = !offline && homeRefreshFailed
        let removal = groups.flatMap { GroupRemovalNotice(model: $0) }
        let hasAny = failed || arriving != nil || removal != nil || inviting != nil || telling != nil || offline
        guard hasAny else { return nil }
        return AnyView(
            Group {
                if failed {
                    FailedRefreshCard {
                        Task { await refreshAhead(force: true) }
                    }
                } else if let arriving {
                    stillArrivingBanner(arriving)
                } else if let removal {
                    removal
                } else if let inviting {
                    GroupInviteCards(model: inviting, dismissed: dismissedGroupInvites) { room in
                        withMotion(Motion.smooth) { dismissedGroupInvites.insert(room) }
                    }
                } else if let telling {
                    AccountHomeNotices(model: telling, hasSomethingToLose: hasThings) {
                        showingRecoveryKey = true
                        showingAccount = true
                    }
                } else if offline {
                    OfflineLine()
                }
            }
            .frame(maxWidth: .infinity)
        )
    }

    /// Persistent 5-icon main navigation bar on top-level module screens (HOME-15). It's a safe-area
    /// inset, so a module's list runs behind it and its last row can still scroll clear.
    private func withModuleNavBar<Content: View>(_ content: Content, module: ModuleID) -> some View {
        content
            .environment(\.bottomBarInset, coveredByBar(module))
            .onPreferenceChange(HidesModuleBar.self) { hides in Task { @MainActor in barHiddenBy = hides ? module : nil } }
            .safeAreaInset(edge: .bottom, spacing: 0) { moduleNavigation(module) }
    }

    /// The same height, handed to pages inside a module's `NavigationStack`, which the inset can't reach.
    private func coveredByBar(_ module: ModuleID) -> CGFloat {
        // The bar's height already counts what floats above it.
        if showsModuleBar(module) { return moduleBarHeight }
        return playerSummary(inside: module) == nil ? 0 : miniPlayerHeight
    }

    private func showsModuleBar(_ module: ModuleID) -> Bool {
        // Open reading pages and photo selections each supply their own bottom controls.
        if module == .reader, reader?.showsLibraryBar == false { return false }
        if barHiddenBy == module { return false }
        return !(module == .photos && photos.isSelecting) && showsMiniPlayer && MainNavTab.showsBar(
            in: module, inChatList: messages.showsListNavigation, inMailList: mail.current.showsInboxControls,
            inSocialList: social?.showsListNavigation ?? true
        )
    }

    @ViewBuilder
    private func moduleNavigation(_ module: ModuleID) -> some View {
        if showsModuleBar(module) {
            MainNavBar(
                current: MainNavTab.lit(in: module),
                onHome: {
                    AlertRouter.shared.navigateManually()
                    open = nil
                    coverIsUp = false
                },
                onSearch: {
                    AlertRouter.shared.navigateManually()
                    prepareContent()
                    if searchModel == nil, let registry {
                        searchModel = SearchModel(search: UniversalSearch(searchers: allSearchers(registry) + [PublicGroupsSearcher()]))
                    }
                    showingAccount = false
                    open = nil
                    coverIsUp = false
                    showingSearch = true
                },
                onWeb: {
                    AlertRouter.shared.navigateManually()
                    prepareContent()
                    bringUp(.web)
                },
                onAsk: {
                    AlertRouter.shared.navigateManually()
                    guard contentSession != nil else { return }
                    if reader == nil { prepareContent() }
                    askTarget = AskTotalityTarget(context: nil, summarizes: false)
                },
                onAccount: {
                    AlertRouter.shared.navigateManually()
                    wireAccountHooks()
                    showingSearch = false
                    open = nil
                    coverIsUp = false
                    showingAccount = true
                }
            )
            .padding(.vertical, Space.s2)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { moduleBarHeight = $0 }
        }
    }

    #if os(iOS)
    private func stillArrivingBanner(_ request: AlertRouter.Request) -> some View {
        HStack(spacing: Space.s3) {
            ProgressView()
            Text("Still arriving")
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
            Spacer(minLength: 0)
            Button("Close") {
                roomRequest = UUID()
                AlertRouter.shared.close()
            }
            .font(Typeface.caption.weight(.medium))
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityLabel("Close waiting notification")
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .itemCard()
    }
    #endif

    #if os(iOS)
    /// Persistent Home / Search / Account shell sharing the 5-icon bottom bar (HOME-15).
    @ViewBuilder private var mainShell: some View {
        if showingAccount {
            accountShellView
        } else if showingSearch {
            searchShellView
        } else {
            home
        }
    }

    private var accountShellView: some View {
        Group {
            if let account {
                #if DEBUG
                AccountView(
                    model: account, activity: activity,
                    onOpenActivity: { module in
                        moduleAfterAccount = module
                        showingAccount = false
                    },
                    opensRecoveryKey: showingRecoveryKey,
                    showsInShell: true,
                    debugRoute: debugAccountRoute
                ) { showingAccount = false }
                .environment(\.openURL, socialLinkAction)
                #else
                AccountView(
                    model: account, activity: activity,
                    onOpenActivity: { module in
                        moduleAfterAccount = module
                        showingAccount = false
                    },
                    opensRecoveryKey: showingRecoveryKey,
                    showsInShell: true
                ) { showingAccount = false }
                .environment(\.openURL, socialLinkAction)
                #endif
            } else {
                ModuleMessage(
                    systemImage: "person.crop.circle.badge.exclamationmark",
                    title: "Sign-in isn't set up",
                    detail: "This build has no backend settings. Your notes aren't affected."
                ) { showingAccount = false }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            #if DEBUG
            if debugAccountRoute == nil || debugAccountRoute == "bottom" || debugAccountRoute == "appearance" {
                shellNavBar(current: .account)
            }
            #else
            shellNavBar(current: .account)
            #endif
        }
        .onDisappear {
            #if DEBUG
            if !showingAccount { debugAccountRoute = nil }
            #endif
        }
    }

    private func consumePendingAccountHandoff() {
        if let room = handoverAfterAccount {
            handoverAfterAccount = nil
            guard let groups, let group = groups.group(room), groups.ownRole(in: group) == .owner else { return }
            AlertRouter.shared.navigateManually()
            open = nil
            homeGroup = room
            groups.requestedHandover = room
            return
        }
        if let module = moduleAfterAccount {
            moduleAfterAccount = nil
            bringUp(module)
        }
    }

    private var searchShellView: some View {
        Group {
            if let registry {
                let activeModel = searchModel ?? SearchModel(search: UniversalSearch(searchers: allSearchers(registry) + [PublicGroupsSearcher()]))
                SearchView(
                    model: activeModel,
                    isHitVisible: isHomeSearchHitVisible,
                    create: searchCreate,
                    recents: .shared,
                    showsInShell: true,
                    onOpen: { hit in
                        showingSearch = false
                        show(hit)
                    },
                    onClose: { showingSearch = false }
                )
                #if DEBUG
                .task {
                    if debugLaunch?.screen == "search", debugLaunch?.state == .sample, activeModel.query.isEmpty {
                        activeModel.applyDebugSample()
                        if searchModel == nil { searchModel = activeModel }
                    }
                }
                #endif
            } else {
                contentMessage { showingSearch = false }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            shellNavBar(current: .search)
        }
    }

    private func shellNavBar(current: MainNavTab) -> some View {
        MainNavBar(
            current: current,
            onHome: {
                AlertRouter.shared.navigateManually()
                showingSearch = false
                showingAccount = false
                open = nil
            },
            onSearch: {
                AlertRouter.shared.navigateManually()
                prepareContent()
                if searchModel == nil, let registry {
                    searchModel = SearchModel(search: UniversalSearch(searchers: allSearchers(registry) + [PublicGroupsSearcher()]))
                }
                showingAccount = false
                showingSearch = true
            },
            onWeb: {
                AlertRouter.shared.navigateManually()
                showingSearch = false
                showingAccount = false
                prepareContent()
                bringUp(.web)
            },
            onAsk: {
                AlertRouter.shared.navigateManually()
                guard contentSession != nil else { return }
                showingSearch = false
                showingAccount = false
                if reader == nil { prepareContent() }
                askTarget = AskTotalityTarget(context: nil, summarizes: false)
            },
            onAccount: {
                AlertRouter.shared.navigateManually()
                wireAccountHooks()
                showingSearch = false
                showingAccount = true
            }
        )
        .padding(.vertical, Space.s2)
    }
    #endif

    private var savedReaderCoverImage: CGImage? {
        guard let cover = homeSnapshot?.readerCover,
              let heroID = homeSnapshot?.heroesByModule?[ModuleID.reader.rawValue]?.itemID,
              cover.itemID == heroID else { return nil }
        return cover.image()
    }

    private var home: some View {
        HomeView(
            glances: homeGlancesForDisplay, bigTile: bigTile, lineLink: lineLink,
            tileActions: homeTileActions,
            onAddReading: { openHomeShortcut(.addReading) },
            groupBar: groups.map {
                AnyView(GroupPillRow(
                    model: $0,
                    selected: $homeGroup,
                    savedPills: homeSnapshot?.groupPills ?? [],
                    onNewMessage: { openHomeShortcut(.newMessage) },
                    onActivity: {
                        AlertRouter.shared.navigateManually()
                        showingActivity = true
                    },
                    dismissedInvites: $dismissedGroupInvites
                ))
            } ?? AnyView(SavedGroupPillRow(
                pills: homeSnapshot?.groupPills ?? [],
                onSelect: { room in
                    prepareContent()
                    homeGroup = room
                },
                onAdd: {
                    prepareContent()
                    groups?.openNewGroupSheet()
                },
                onActivity: {
                    AlertRouter.shared.navigateManually()
                    showingActivity = true
                }
            )),
            groupScreen: groups.flatMap { model in
                guard let homeGroup else { return nil }
                if model.wasRemoved(from: homeGroup) {
                    return AnyView(GroupRemovedView(model: model, room: homeGroup) { self.homeGroup = nil }.padding(Space.s4))
                }
                if let group = model.group(homeGroup) ?? model.savedGroup(homeGroup) {
                    return AnyView(GroupView(model: model, group: group).onAppear { AppTiming.shared.end(module: .groups) })
                }
                let invite = model.invites.first { $0.room == homeGroup }
                let isRetrying = invite.map { model.joining == $0 } ?? false
                let failed = !isRetrying && (invite.map { model.failedJoins.contains($0) || model.pendingChannels.contains($0) } ?? false)
                let name = model.pendingJoinRequests.first { $0.groupRoomId == homeGroup }?.groupName
                if failed, let invite {
                    return AnyView(
                        VStack(spacing: Space.s4) {
                            ModuleHeader(name ?? "Group", backTitle: "Home", onBack: { self.homeGroup = nil })
                            ProblemCard("Couldn’t finish joining", systemImage: "exclamationmark.triangle", detail: "Try again to finish opening this group.") {
                                HeaderPill("Try again", isProminent: true) { Task { await model.join(invite, openImmediately: true) } }
                            }
                        }
                        .padding(Space.s4)
                    )
                }
                return AnyView(
                    GroupJoiningView(name: name, onBack: { self.homeGroup = nil }) { await model.refreshOpenGroup(homeGroup) }
                        .padding(Space.s4)
                )
            },
            notices: homeNotices,
            greeting: {
                #if DEBUG
                if debugLaunch?.state == .sample { return "Good morning" }
                #endif
                return isBringingOver ? "Welcome back" : nil
            }(),
            onRefresh: {
                await HomeRefresh.run {
                    if let groups, let homeGroup {
                        await groups.refreshOpenGroup(homeGroup)
                    } else {
                        await refreshAhead(force: true)
                    }
                }
            },
            onLeaveGroup: { homeGroup = nil },
            onOutbox: { showingOutbox = true },
            debugScroll: {
                #if DEBUG
                debugLaunch?.scrollPosition
                #else
                nil
                #endif
            }(),
            readerCoverImage: savedReaderCoverImage,
            onHomeAppear: {
                if !loggedHomeAppeared {
                    loggedHomeAppeared = true
                    Self.launchMark("Home view appeared")
                    #if os(iOS)
                    CallRinger.shared.prepareAudioAfterHome()
                    #endif
                }
            }
        ) { module in
            AlertRouter.shared.navigateManually()
            AppTiming.shared.begin(module: module)
            if module == .groups {
                homeGroup = groups?.openHomeTile()
                return
            }
            if [.reader, .calendar, .web, .mail, .photos, .tasks, .weather, .clock, .contacts, .hiking, .ai, .player, .news, .health].contains(module) { prepareContent() }
            bringUp(module, alreadyTimed: true)
        } onOpenReference: { ref in
            AlertRouter.shared.navigateManually()
            prepareContent()
            show(ref)
        } onSearch: {
            AlertRouter.shared.navigateManually()
            prepareContent()
            if searchModel == nil, let registry {
                searchModel = SearchModel(search: UniversalSearch(searchers: allSearchers(registry) + [PublicGroupsSearcher()]))
            }
            showingSearch = true
        } onWeb: {
            AlertRouter.shared.navigateManually()
            prepareContent()
            bringUp(.web)
        } onAsk: {
            AlertRouter.shared.navigateManually()
            guard open == nil, contentSession != nil else { return }
            if reader == nil { prepareContent() }
            askTarget = AskTotalityTarget(context: nil, summarizes: false)
        } onAccount: {
            AlertRouter.shared.navigateManually()
            wireAccountHooks()
            showingAccount = true
        } onActivity: {
            AlertRouter.shared.navigateManually()
            showingActivity = true
        }
        #if DEBUG
        // Screenshot fixtures share the real tile views. Never dispatch their actions to account services.
        .allowsHitTesting(debugLaunch?.state != .sample)
        .accessibilityHidden(debugLaunch?.state == .sample)
        #endif
        .placesOfferedAdd(above: Metric.tabBar)
        .toastNotice($homeNotice, bottomInset: Metric.tabBar + Space.s4, onUndo: homeMailUndo)
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: .totalityOpenShortcut)) { note in
            guard let raw = note.object as? String else { return }
            if raw.hasPrefix("group:") {
                let room = String(raw.dropFirst("group:".count))
                homeGroup = groups?.group(room) != nil ? room : groups?.openHomeTile()
                return
            }
            if raw == "groups" {
                homeGroup = groups?.openHomeTile()
                return
            }
            guard let target = ModuleID(rawValue: raw) else { return }
            prepareContent()
            switch target {
            case .tasks:
                quickAddingTask = true
                bringUp(.tasks)
            case .calendar:
                calendar?.mode = .day
                bringUp(.calendar)
            case .clock:
                clock?.requestedTab = .timers
                bringUp(.clock)
            case .player:
                music?.resumePlayback()
                bringUp(.player)
            default:
                bringUp(target)
            }
        }
        #endif
        .onAppear {
            AppTiming.shared.end("launch")
            wireAccountHooks()
            #if DEBUG
            if let debugLaunch, !debugApplied {
                debugApplied = true
                if debugLaunch.screen == "account" || debugLaunch.screen.hasPrefix("account:") {
                    wireAccountHooks()
                    let parts = debugLaunch.screen.split(separator: ":", maxSplits: 1).map(String.init)
                    debugAccountRoute = parts.count > 1 ? parts[1] : debugLaunch.scrollPosition
                    showingAccount = true
                } else {
                    switch debugLaunch.screen {
                    case "search":
                        prepareContent()
                        if searchModel == nil {
                            searchModel = SearchModel(search: UniversalSearch(searchers: registry.map { allSearchers($0) + [PublicGroupsSearcher()] } ?? []))
                        }
                        if debugLaunch.state == .sample {
                            searchModel?.applyDebugSample()
                        }
                        showingSearch = true
                    case "home:newgroup":
                        prepareContent()
                        applyDebugState(DebugScreenLaunch(screen: "home", state: .sample, scrollPosition: nil, facesPath: debugLaunch.facesPath))
                        groupPageDebug = DebugGroupPage(id: "newgroup")
                    case "home:joingroup":
                        prepareContent()
                        applyDebugState(DebugScreenLaunch(screen: "home", state: .sample, scrollPosition: nil, facesPath: debugLaunch.facesPath))
                        groupPageDebug = DebugGroupPage(id: "joinlink")
                    case "home:handover":
                        prepareContent()
                        applyDebugState(DebugScreenLaunch(screen: "home", state: .sample, scrollPosition: nil, facesPath: debugLaunch.facesPath))
                        showingHandoverDebug = true
                    case "activity":
                        if debugLaunch.state == .sample {
                            social = makeSocial()
                            showingNotificationsDebug = true
                        } else { showingActivity = true }
                    case "outbox":
                        showingOutbox = true
                    case "notifications":
                        if debugLaunch.state == .sample { social = makeSocial() }
                        showingNotificationsDebug = true
                    case "report":
                        showingReportDebug = true
                    case "home":
                        if debugLaunch.state == .failed { homeRefreshFailed = true }
                        if debugLaunch.state == .sample {
                            prepareContent()
                            applyDebugState(debugLaunch)
                        }
                    default:
                        if let target = debugLaunch.contentTarget {
                            prepareContent()
                            applyDebugState(debugLaunch)
                            if target.module == .reader, debugLaunch.scrollPosition == "article", debugLaunch.state == .sample {
                                if social == nil { social = makeSocial() }
                                open = .social
                            } else if let documentPage, let debugDocument {
                                debugDocumentSheet = DebugDocumentSheet(id: documentPage, model: debugDocument)
                            } else if target.module == .groups, debugLaunch.scrollPosition != nil {
                                homeGroup = GroupsModel.debugTrailCrew
                            } else if target.module == .ai, debugLaunch.scrollPosition == "ask-here" {
                                // The half sheet over Home, as a menu's Ask opens it.
                                _ = debugAskPage
                                applyDebugState(DebugScreenLaunch(screen: "home", state: .sample, scrollPosition: nil,
                                                                  facesPath: debugLaunch.facesPath))
                                askTarget = AskTotalityTarget(context: AIAskContext(id: "sample-permit", module: .reader),
                                                              summarizes: false)
                            } else if !routeDebugContentTarget(target) {
                                open = target.module
                            }
                        }
                    }
                }
            }
            #endif
        }
        #if os(iOS)
        // The first chat is when alerts start to matter, once the person has opened Messages; never at launch or
        // in setup. Mail asks the same way for Gmail's instant alerts. iOS asks only once.
        .onChange(of: open == .messages && !messages.chats.isEmpty) { _, matters in
            guard matters, isSignedIn else { return }
            Task { await NotificationHub.shared.askPermission() }
        }
        .onChange(of: open == .mail) { _, inMail in
            guard inMail, isSignedIn, GmailPushSettings.shared.isOn, PushSetup.plan() != nil else { return }
            Task { await NotificationHub.shared.askPermission() }
        }
        #endif
        .modifier(AccountHookListeners(
            showingAccount: showingAccount,
            contentSession: contentSession,
            accountPhase: account?.phase,
            onWire: wireAccountHooks
        ))
        // A request to open a doc, or the answer to one, goes into Activity.
        .task(id: "\(groups?.docAccessRevision.uuidString ?? "") \(groups?.groups.count ?? 0)") {
            guard let groups, let owner = contentSession?.owner else { return }
            let notes = await groups.docAccessNotes(owner: owner)
            ActivityLog.shared.record(notes, owner: owner)
        }
        .onChange(of: alertRevisions) { previous, current in
            for (module, revision) in current where previous[module] != revision {
                moduleChanged(module)
            }
        }
        // Placement and list edits affect saved copies without retrying unrelated alerts.
        .onReceive(NotificationCenter.default.publisher(for: ChatPlacement.changedNotification)) { _ in
            if messages.phase == .ready { saveModuleSnapshot(.messages) }
        }
        .onChange(of: messages.mutedChats) {
            if messages.phase == .ready { saveModuleSnapshot(.messages) }
        }
        .onChange(of: tasks?.lists) {
            if tasks?.phase == .ready { saveModuleSnapshot(.tasks) }
        }
        // Groups load once Messages is connected; Home never signs in to it. They load again when rooms
        // change, as when an invite arrives or someone joins.
        .task(id: GroupsLoadKey(phase: String(describing: messages.phase), revision: messages.sharedContentRevision, model: groups.map(ObjectIdentifier.init))) {
            #if DEBUG
            if debugLaunch?.state == .sample { return }
            #endif
            guard let groups else { return }
            if case .unavailable = messages.phase {} else if messages.phase != .ready { return }
            await groups.load()
        }
        // Home's layout is the signed-in account's own, and a new account's Home starts fresh.
        .defaultAppStorage(accountDefaults)
        .id(followedAccount)
        .alert("Messages", isPresented: Binding(
            get: { homeChatNotice != nil },
            set: { if !$0 { homeChatNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(homeChatNotice ?? "")
        }
    }

    private var alertRevisions: [ModuleID: Int] {
        let revisions: [ModuleID: Int?] = [
            .messages: messages.alertRevision, .mail: mail.current.alertRevision,
            .reader: reader?.alertRevision, .tasks: tasks?.alertRevision,
            .calendar: calendar?.alertRevision, .groups: groups?.alertRevision,
            .social: social?.alertRevision, .clock: clock?.alertRevision,
            .weather: weather?.alertRevision, .health: health?.alertRevision,
            .ai: ai?.alertRevision
        ]
        return revisions.compactMapValues { $0 }
    }

    private func moduleChanged(_ module: ModuleID) {
        switch module {
        case .messages:
            groups?.privateMessageRevision = UUID()
            if messages.phase == .ready { saveModuleSnapshot(module) }
        case .reader where reader?.phase == .ready,
             .tasks where tasks?.phase == .ready,
             .calendar where calendar?.phase == .ready:
            saveModuleSnapshot(module)
        default: break
        }
        #if os(iOS)
        Task { await AlertRouter.shared.retry(module: module) }
        #endif
    }

    private struct GroupsLoadKey: Equatable {
        let phase: String
        let revision: UUID
        let model: ObjectIdentifier?
    }

    private var taskReviews: [TaskReview] {
        guard let ai else { return [] }
        return ai.laterItems.map { item in
            let ref = ContentRef(module: .ai, kind: .aiMemory, id: item.id, keyRef: .crk(objectID: item.id),
                                 preview: .init(title: item.title))
            var state = TaskReview.State.planned
            var open: (@MainActor () -> Void)?
            switch item.kind {
            case .planned: break
            case .outcome: state = .outcome
            case .needsReview(let reminder):
                state = .needsReview
                open = {
                    ai.openReminder(reminder)
                    bringUp(.ai)
                }
            }
            return TaskReview(ref: ref, date: item.date, state: state, detail: item.detail,
                              isHighlighted: item.id == ai.highlightedFollowUp, open: open)
        }
    }

    @ViewBuilder private var liveTasksScreen: some View {
            if let tasks {
                TasksHomeView(model: tasks, shared: sharedLists, reviews: taskReviews, cancelReview: { ref in
                    guard let bridge = registry?.handler(for: ref) as? TaskScheduleBridge else { throw ContentSetup.SignedOut() }
                    try await bridge.cancel(ref)
                }, onClose: closeModule)
                    .onAppear { if tasks.phase == .ready { AppTiming.shared.end(module: .tasks) } }
                    // Someone was asked in, joined or left.
                    .onChange(of: messages.sharedContentRevision) { Task { await sharedLists?.refresh() } }
                    .onChange(of: tasks.phase) { _, phase in
                        if phase == .ready {
                            AppTiming.shared.end(module: .tasks)
                            saveModuleSnapshot(.tasks)
                        }
                    }
                    .onChange(of: tasks.refreshFailed) { _, failed in
                        if failed { Haptics.play(.fail) }
                    }
            } else {
                contentMessage { open = nil }
            }
    }

    @ViewBuilder
    private func module(_ id: ModuleID) -> some View {
        switch id {
        case .reader:
            if let reader {
                ReaderHomeView(model: reader, showsPlaybackControls: showsMiniPlayer, onClose: closeModule)
                    .environment(\.openURL, contentLinkAction)
                    .onAppear { if reader.phase == .ready { AppTiming.shared.end(module: .reader) } }
                    .onChange(of: messages.sharedContentRevision) { Task { await reader.shared?.refresh() } }
                    .onChange(of: reader.phase) { _, phase in
                        if phase == .ready {
                            AppTiming.shared.end(module: .reader)
                            saveModuleSnapshot(.reader)
                        }
                    }
                    .onChange(of: reader.libraryRefreshFailed) { _, failed in
                        if failed { Haptics.play(.fail) }
                    }
            } else {
                contentMessage { open = nil }
            }
        case .calendar:
            if let calendar {
                CalendarHomeView(model: calendar, onClose: closeModule, onOpen: { ref in
                    guard self.calendar === calendar, open == .calendar else { return }
                    show(ref)
                })
                .onAppear { if calendar.phase == .ready { AppTiming.shared.end(module: .calendar) } }
                .onChange(of: weather?.calendarForecastRevision) { Task { await calendar.reloadDayForecast() } }
                .onChange(of: calendar.phase) { _, phase in
                    if phase == .ready {
                        AppTiming.shared.end(module: .calendar)
                        saveModuleSnapshot(.calendar)
                    }
                }
                .onChange(of: calendar.refreshFailed) { _, failed in
                    if failed { Haptics.play(.fail) }
                }
            } else {
                contentMessage { open = nil }
            }
        case .web:
            if let web {
                WebHomeView(model: web, backTitle: ModuleEntry.all.first { $0.id == webReturn?.module }?.name ?? "Home", onClose: closeWeb)
                    .onAppear { AppTiming.shared.end(module: .web) }
            } else {
                contentMessage { open = nil }
            }
        case .tasks:
            #if DEBUG
            if let taskSample {
                TasksHomeView(model: taskSample.model, shared: taskSample.shared, onClose: closeModule)
            } else if debugLaunch?.module == .tasks && debugLaunch?.state == .sample {
                SkeletonList(rows: 6)
            } else { liveTasksScreen }
            #else
            liveTasksScreen
            #endif
        case .clock:
            if let clock {
                ClockHomeView(model: clock, onClose: closeModule)
                    .onAppear { if clock.phase == .ready { AppTiming.shared.end(module: .clock) } }
                    .onChange(of: clock.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .clock) } }
            } else {
                contentMessage { open = nil }
            }
        case .weather:
            if let weather {
                WeatherHomeView(model: weather, onClose: closeModule)
                    .onAppear { if weather.phase == .ready { AppTiming.shared.end(module: .weather) } }
                    .onChange(of: weather.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .weather) } }
            } else {
                contentMessage { open = nil }
            }
        case .contacts:
            if let contacts {
                ContactsHomeView(model: contacts, onClose: closeModule)
                    .onAppear { if contacts.phase == .ready { AppTiming.shared.end(module: .contacts) } }
                    .onChange(of: contacts.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .contacts) } }
            } else {
                contentMessage { open = nil }
            }
        case .news:
            if let news {
                NewsHomeView(model: news, onClose: closeModule, onOpen: show, listenBar: newsListenBar)
                    .onAppear { AppTiming.shared.end(module: .news) }
            }
            else { contentMessage { open = nil } }
        case .hiking:
            if let hiking {
                HikingHomeView(model: hiking, onClose: closeModule)
                    .onAppear { AppTiming.shared.end(module: .hiking) }
            } else {
                contentMessage { open = nil }
            }
        case .health:
            if let health {
                HealthHomeView(model: health, onClose: closeModule)
                    .onAppear { if health.phase == .ready { AppTiming.shared.end(module: .health) } }
                    .onChange(of: health.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .health) } }
            } else {
                contentMessage { open = nil }
            }
        case .ai:
            if let ai {
                SwiftUI.Group {
                    if showsDebugAskLog {
                        AIActivityView(model: ai, onDone: closeModule)
                    } else if debugAskPage {
                        AIHomeView(model: ai, onOpenActivitySource: { source in
                            guard self.ai === ai else { return }
                            show(source)
                        }, onOpenModule: { module in
                            guard self.ai === ai else { return }
                            open = module
                        }, onClose: closeModule)
                    }
                }
                .onAppear { AppTiming.shared.end(module: .ai) }
            } else {
                contentMessage { open = nil }
            }
        case .player:
            if let music {
                MusicHomeView(model: music, onClose: closeModule)
                    .onAppear { AppTiming.shared.end(module: .player) }
            } else {
                contentMessage { open = nil }
            }
        case .mail:
            MailHomeView(
                model: mail.current, onClose: closeModule, onOpenLink: openMailLink,
                loadArticles: {
                    #if DEBUG
                    if let debugLaunch, debugLaunch.state != .normal {
                        if social == nil { social = makeSocial() }
                        return try social?.sampleArticleMail() ?? []
                    }
                    #endif
                    guard let server = makeArticleServer() else { return [] }
                    return try await server.articleMail()
                },
                openArticle: { id, _ in
                    if social == nil { social = makeSocial() }
                    social?.requestedPost = id
                    bringUp(.social)
                },
                unsubscribeArticle: { handle in
                    #if DEBUG
                    if let debugLaunch, debugLaunch.state != .normal {
                        _ = try await social?.articleSubscription(handle, subscribe: false)
                        return
                    }
                    #endif
                    guard let server = makeArticleServer() else { throw SocialError.signedOut }
                    _ = try await server.articleSubscription(handle, subscribe: false)
                },
                blockList: messages.blockList, onOpenAccount: { showingAccount = true }
            )
                .id(ObjectIdentifier(mail.current))
                .environment(\.contactEditor, suggestedContactEditor)
                .onAppear { if mail.current.phase == .ready { AppTiming.shared.end(module: .mail) } }
                .onChange(of: mail.current.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .mail) } }
        #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
        case .calls:
            VoiceCallsHome(calls: voiceCalls, people: messages.people, chats: voiceChats,
                           history: contacts?.calls ?? [], historyDate: contacts?.now ?? Date(),
                           ready: voiceService != nil, listOverride: callsListOverride, close: closeModule)
                .onAppear { AppTiming.shared.end(module: .calls) }
        #endif
        case .messages:
            MessagesHomeView(model: messages, onClose: closeModule, onOpenAccount: {
                wireAccountHooks()
                showingAccount = true
            })
                #if DEBUG
                .sampleContactSheet { close in
                    AnyView(ContactsModel.sampleShareCard(close: close))
                }
                #endif
                .environment(\.chatPlacementDefaults, accountDefaults)
                .sheet(isPresented: Binding(get: { messageList != nil }, set: { if !$0 { messageList = nil } })) {
                    if let link = messageList { messageListPage(link) }
                }
                .onChange(of: messages.sharedContentRevision) { messageList = nil }
                .environment(\.chatPersonDestination, { destination in
                    switch destination {
                    case .mail(let handle):
                        mail.current.requestedRecipients = [MailDomain.address(for: handle)]
                        bringUp(.mail)
                    case .profile(let handle):
                        if social == nil { social = makeSocial() }
                        social?.requestedProfile = handle
                        bringUp(.social)
                    case .contact(let handle):
                        contacts?.requestedCard = contacts?.live.first { $0.username == handle }?.id
                        bringUp(.contacts)
                    }
                })
                .environment(\.chatEventChoices, {
                    (calendar?.events ?? []).map {
                        ChatEventChoice(id: $0.id, title: $0.title, start: $0.start, end: $0.end, allDay: $0.isAllDay)
                    }
                })
                .environment(\.openURL, contentLinkAction)
                .environment(\.contactEditor, suggestedContactEditor)
                .onAppear { if messages.phase == .ready { AppTiming.shared.end(module: .messages) } }
                .onChange(of: messages.phase) { _, phase in
                    if phase == .ready {
                        AppTiming.shared.end(module: .messages)
                        saveModuleSnapshot(.messages)
                    }
                }
                .onChange(of: messages.refreshFailed) { _, failed in
                    if failed { Haptics.play(.fail) }
                }
        case .photos:
            PhotosHomeView(model: photos, onClose: closeModule, onOpenAccount: {
                wireAccountHooks()
                showingAccount = true
            })
                .id(ObjectIdentifier(photos))
                .onAppear { if photos.phase == .ready { AppTiming.shared.end(module: .photos) } }
                .onChange(of: photos.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .photos) } }
        case .social:
            if let social = social ?? makeSocial() {
                SocialHomeView(model: social, sharedRevision: { contentSession == nil ? nil : sharedAccessRevision }, onClose: closeModule)
                    .environment(\.openURL, socialLinkAction)
                    .onAppear {
                        if self.social == nil { self.social = social }
                        if social.phase == .ready { AppTiming.shared.end(module: .social) }
                    }
                    .onChange(of: social.phase) { _, phase in if phase == .ready { AppTiming.shared.end(module: .social) } }
            } else {
                ModuleMessage(
                    systemImage: "person.crop.circle.badge.exclamationmark",
                    title: "Sign-in isn't set up",
                    detail: "This build has no backend settings, so Social can't open."
                ) { open = nil }
            }
        default:
            ModuleMessage(
                systemImage: "hammer",
                title: ModuleEntry.all.first { $0.id == id }?.name ?? "This module",
                detail: "This isn't built yet. The Reader, Calendar, and Web are ready to use."
            ) { open = nil }
        }
    }

    /// The sheets that can come up anywhere. Only the top screen presents them, since a screen under a
    /// cover can't. Search opens from Home or any module's main nav bar.
    private func rootSheets(_ content: some View, presenter: ModuleID?) -> some View {
        let isTop = open == presenter
        func gate(_ value: Binding<Bool>) -> Binding<Bool> {
            Binding(get: { isTop && value.wrappedValue }, set: { value.wrappedValue = $0 })
        }
        return handoffSheets(content, isTop: isTop)
            #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
            .modifier(VoiceCallPresentation(calls: voiceCalls, people: messages.people, showingCalls: open == .calls, isTop: isTop))
            #endif
            .modifier(ModuleSharingEnvironment(chatPresenter: chatSharePresenter(from: presenter), photoSaver: photoCopySaver, groupPresenter: groupFilePresenter, groupDocs: groupDocPresenter))
            // On whatever is on top, so a date tapped in a full-screen chat still asks.
            .confirmationDialog(mentionedDate?.shown ?? "", isPresented: gate(dateMentionShown), titleVisibility: .visible) {
                dateMentionActions
            }
            .alert(reminderProblem ?? "", isPresented: gate(Binding(get: { reminderProblem != nil }, set: { if !$0 { reminderProblem = nil } }))) {
                Button("OK", role: .cancel) {}
            }
            .modifier(KeyRequest(isPresented: gate($askingForKey), backup: account?.backup, onDone: finishAskingForKey))
            #if os(macOS)
            .sheet(isPresented: gate($showingAccount), onDismiss: {
                #if DEBUG
                debugAccountRoute = nil
                #endif
                if let room = handoverAfterAccount {
                    handoverAfterAccount = nil
                    guard let groups, let group = groups.group(room), groups.ownRole(in: group) == .owner else { return }
                    AlertRouter.shared.navigateManually()
                    open = nil
                    homeGroup = room
                    groups.requestedHandover = room
                    return
                }
                guard let module = moduleAfterAccount else { return }
                moduleAfterAccount = nil
                bringUp(module)
            }) {
                if let account {
                    #if DEBUG
                    AccountView(model: account, activity: activity, onOpenActivity: { module in
                        moduleAfterAccount = module
                        showingAccount = false
                    }, opensRecoveryKey: showingRecoveryKey, debugRoute: debugAccountRoute) { showingAccount = false }
                    .environment(\.openURL, socialLinkAction)
                    #else
                    AccountView(model: account, activity: activity, onOpenActivity: { module in
                        moduleAfterAccount = module
                        showingAccount = false
                    }, opensRecoveryKey: showingRecoveryKey) { showingAccount = false }
                    .environment(\.openURL, socialLinkAction)
                    #endif
                } else {
                    ModuleMessage(
                        systemImage: "person.crop.circle.badge.exclamationmark",
                        title: "Sign-in isn't set up",
                        detail: "This build has no backend settings. Your notes aren't affected."
                    ) { showingAccount = false }
                }
            }
            #endif
            .sheet(item: Binding(get: { isTop ? linkedProfile : nil }, set: { linkedProfile = $0 })) { linked in
                if let account {
                    personCard(linked.username, account: account) { linkedProfile = nil }
                        .environment(\.openURL, socialLinkAction)
                } else {
                    ModuleMessage(
                        systemImage: "person.crop.circle.badge.exclamationmark",
                        title: "Sign-in isn't set up",
                        detail: "This build has no backend settings, so profiles can't open."
                    ) { linkedProfile = nil }
                }
            }
            .sheet(item: Binding(get: { isTop ? profileEditor : nil }, set: { profileEditor = $0 }),
                   onDismiss: { social?.profileChanged() }) { mode in
                if let account { ProfileEditorSheet(model: account, mode: mode) { profileEditor = nil } }
            }
            .sheet(isPresented: gate($showingActivity), onDismiss: openActivityTarget) {
                GroupAwareActivity(model: groups, room: homeGroup, onOpen: { entry in
                    activityTarget = entry.target
                    showingActivity = false
                }) { showingActivity = false }
            }
            .sheet(item: Binding(get: { isTop ? newTaskRequest : nil }, set: { newTaskRequest = $0 })) { request in
                if let tasks {
                    NewTaskSheet(model: tasks, title: request.title, list: request.list) { _ in newTaskRequest = nil }
                } else {
                    contentMessage { newTaskRequest = nil }
                }
            }
            .sheet(isPresented: gate($showingOutbox), onDismiss: openPending) {
                OutboxView { showingOutbox = false }
            }
            .sheet(isPresented: gate($quickAddingTask)) {
                if let tasks {
                    QuickAddView(model: tasks, bucket: .today) { quickAddingTask = false }
                }
            }
            #if os(macOS)
            .sheet(isPresented: gate($showingSearch), onDismiss: openPending) {
                if let registry {
                    let activeModel = searchModel ?? SearchModel(search: UniversalSearch(searchers: allSearchers(registry) + [PublicGroupsSearcher()]))
                    // FIND-01: Search always covers every module regardless of legacy Home visibility.
                    // Stage 3 carry: reusing `searchModel` keeps query, results, and scroll place on return.
                    SearchView(model: activeModel, isHitVisible: isHomeSearchHitVisible,
                               create: searchCreate, recents: .shared, onOpen: show) {
                        showingSearch = false
                    }
                } else {
                    contentMessage { showingSearch = false }
                }
            }
            #endif
            #if DEBUG
            .sheet(isPresented: gate($showingContactsSettingsDebug)) {
                contacts?.sampleSettings { showingContactsSettingsDebug = false }
            }
            .sheet(isPresented: $showingNotificationsDebug) {
                if let social, let launch = debugLaunch, launch.state == .sample,
                   launch.screen == "activity" || ["lock", "m-ntf2"].contains(launch.scrollPosition ?? "") {
                    SocialDebugAlerts(model: social, page: launch.scrollPosition ?? "activity") {
                        showingNotificationsDebug = false
                    }
                } else {
                NavigationStack {
                    NotificationsSettingsView(hub: .shared)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showingNotificationsDebug = false }
                            }
                        }
                }
                }
            }
            .sheet(isPresented: $showingReportDebug) {
                UnifiedReportSheet(target: .chat(name: "Trail Crew"), onReport: { _ in true }, onClose: { showingReportDebug = false })
            }
            .modifier(DebugGroupPages(page: $groupPageDebug))
            .sheet(item: $debugDocumentSheet) { sheet in
                DebugGroupsPreview.documentView(model: sheet.model)
            }
            .sheet(isPresented: $showingHandoverDebug) {
                DebugGroupsPreview.handoverView { showingHandoverDebug = false }
                    .presentationDetents([.fraction(0.65), .large])
            }
            #endif
            .modifier(contentSheets(presenter: presenter))
            .modifier(StrandedDraftAlert(groups: groups))
    }

    private func contentSheets(presenter: ModuleID?) -> some ViewModifier {
        let revision = contentRevision
        return ContentSheets(
            share: shareBinding(presenter: presenter, revision: revision, stagedID: shareRequest?.id),
            ask: askBinding(presenter: presenter, revision: revision, stagedID: askTarget?.id),
            askAction: AskTotalityAction { context in
                guard open == presenter, contentRevision == revision, contentSession != nil else { return }
                if reader == nil { prepareContent() }
                askTarget = AskTotalityTarget(context: context)
            },
            shareSheet: { staged in
                ShareToChatSheet(
                    model: messages, request: staged.request, owner: staged.session.owner,
                    canDeliver: { shareRequest?.id == staged.id && staged.canPresent(session: contentSession, presenter: open) },
                    onDone: { if shareRequest?.id == staged.id { shareRequest = nil } }
                )
                .presentationDetents([.large])
            },
            askSheet: { target in askSheet(target, presenter: presenter, revision: revision) }
        )
    }

    @ViewBuilder private func askSheet(_ target: AskTotalityTarget, presenter: ModuleID?, revision: UUID) -> some View {
        if let ai {
            AIHomeView(
                model: ai, about: target.context, autoSummarize: target.summarizes,
                canUse: {
                    #if DEBUG
                    if requestedDebugLaunch?.module == .ai, requestedDebugLaunch?.scrollPosition == "ask-here" { return true }
                    #endif
                    return askTarget?.id == target.id && open == presenter && contentRevision == revision && contentSession != nil
                },
                prompt: target.prompt,
                onOpenActivitySource: { source in
                    guard askTarget?.id == target.id, contentRevision == revision else { return }
                    clearAsk()
                    show(source)
                },
                onOpenModule: { module in
                    guard askTarget?.id == target.id, contentRevision == revision else { return }
                    clearAsk()
                    open = module
                },
                isSheet: true,
                onClose: { if askTarget?.id == target.id { clearAsk() } }
            )
            .presentationBackground { Backdrop() }
        } else {
            contentMessage { if askTarget?.id == target.id { clearAsk() } }
        }
    }

    /// Search's + Task, + Note and Ask, each done once the search sheet has gone.
    private var searchCreate: SearchCreate {
        SearchCreate(
            task: { words in finishSearch(with: .task(words)) },
            note: { words in finishSearch(with: .note(words)) },
            ask: ai == nil ? nil : { words in finishSearch(with: .ask(words)) }
        )
    }

    private func finishSearch(with request: SearchCreateRequest) {
        #if os(iOS)
        showingSearch = false
        open = nil
        runPendingCreate(request)
        #else
        pendingCreate = request
        showingSearch = false
        #endif
    }

    private func runPendingCreate(_ request: SearchCreateRequest) {
        guard contentSession != nil, open == nil else { return }
        switch request {
        case .task(let words):
            newTaskRequest = NewTaskRequest(title: words)
        case .note(let words):
            guard let reader else { return }
            let session = contentSession
            Task {
                let item = await reader.newNote(title: words)
                guard contentSession == session, open == nil else { return }
                // A note that couldn't be made opens Reader anyway, where its notice says so.
                if let item { reader.requestedItem = item.id }
                bringUp(.reader)
            }
        case .ask(let words):
            askTarget = AskTotalityTarget(context: nil, summarizes: false, prompt: words)
        }
    }

    /// Opens what search asked for, now its sheet is down. A cover can't come up while a sheet leaves.
    private func openPending() {
        if let request = pendingCreate {
            pendingCreate = nil
            pendingOpen = nil
            runPendingCreate(request)
        } else if let ref = pendingNewsRef {
            pendingNewsRef = nil
            pendingOpen = nil
            openNewsArticle(ref)
        } else if let pendingOpen {
            self.pendingOpen = nil
            open = pendingOpen
        }
    }

    private var homeGlancesForDisplay: [ModuleID: ModuleGlance] {
        #if DEBUG
        if debugLaunch?.screen == "home", debugLaunch?.state == .empty {
            return [:]
        }
        if debugLaunch?.screen == "home", debugLaunch?.state == .sample {
            var sample: [ModuleID: ModuleGlance] = [:]
            for id in FixedHomeLayout.allModules {
                sample[id] = ModuleGlance(lines: ["Sample"], isQuiet: false)
            }
            return sample
        }
        #endif
        return glances
    }

    private var homeMailUndo: (() -> Void)? {
        let inbox = mail.current
        guard let id = homeNotice?.id, inbox.undo?.id == id else { return nil }
        return {
            Task { @MainActor in
                guard mail.current === inbox, inbox.undo?.id == id else { return }
                await inbox.undoLast()
            }
        }
    }

    private func showHomeUndo(_ inbox: MailModel) {
        guard mail.current === inbox, let undo = inbox.undo else { return }
        homeNotice = ToastNotice(id: undo.id, message: undo.label, hasUndo: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(NoticeDuration.undo))
            inbox.dismissUndo(undo.id)
        }
    }

    private func openHomeShortcut(_ shortcut: HomeShortcut) {
        prepareContent()
        bringUp(shortcut.module)
        homeLaunch = HomeLaunch(shortcut)
    }

    private func homeTileActions(_ module: ModuleID) -> [HomeTileAction] {
        switch module {
        case .reader:
            // Approved `m-tile-light.jpg`: Listen (when offered), Open, Add to Tasks.
            let offersListen = reader?.homeOffersListen == true
            let playing = offersListen && reader?.homeIsListening == true && reader?.listen.isPaused == false
            return HomeTileAction.readerMenu(
                offersListen: offersListen,
                isPlaying: playing,
                onListen: {
                    guard let reader, self.reader === reader else { return }
                    if playing {
                        if reader.homeIsListening && !reader.listen.isPaused { reader.listen.togglePause() }
                    } else if reader.homeCanListen {
                        Task { await reader.playFromHome() }
                    } else if let front = reader.frontOfShelf, reader.homeOffersListen {
                        reader.listenWhenOpened = true
                        reader.requestedItem = front.id
                        bringUp(.reader)
                    }
                },
                onOpen: {
                    prepareContent()
                    bringUp(.reader)
                },
                onAddToTasks: {
                    prepareContent()
                    let title = reader?.frontOfShelf?.title ?? homeSnapshot?.heroesByModule?[ModuleID.reader.rawValue]?.title ?? ""
                    newTaskRequest = NewTaskRequest(title: title)
                }
            )
        case .messages:
            return HomeTileAction.messagesMenu(
                onNewMessage: { openHomeShortcut(.newMessage) },
                onMarkAllRead: {
                    guard let service = messages.connectedService else { return }
                    Task { @MainActor in
                        guard messages.connectedService === service else { return }
                        let complete = await messages.markAllReadFromHome()
                        guard messages.connectedService === service else { return }
                        homeNotice = ToastNotice(message: complete ? "All read" : "Some chats couldn’t be marked read")
                    }
                },
                onSearch: { openHomeShortcut(.searchMessages) }
            )
        case .calendar:
            return HomeTileAction.calendarMenu(
                onNewEvent: { openHomeShortcut(.newEvent) },
                onToday: {
                    prepareContent()
                    calendar?.showToday()
                    calendar?.mode = .day
                    bringUp(.calendar)
                }
            )
        case .tasks:
            return HomeTileAction.tasksMenu(
                onAddTask: {
                    prepareContent()
                    quickAddingTask = true
                },
                onUpcoming: { openHomeShortcut(.upcoming) }
            )
        case .mail:
            let inbox = mail.current
            var itemActions: [HomeTileAction] = []
            if let target = inbox.homeOpen {
                for (title, icon, operation) in [
                    ("Mark read", "envelope.open", MailHomeAction.markRead),
                    ("Archive", "archivebox", MailHomeAction.archive)
                ] {
                    itemActions.append(HomeTileAction(title, systemImage: icon) {
                        Task { @MainActor in
                            guard mail.current === inbox,
                                  let current = inbox.homeUnreadConversations.first(where: { $0.id == target.id }),
                                  current.latest.id == target.latest.id else { return }
                            await inbox.performFromHome(operation, on: current)
                            showHomeUndo(inbox)
                        }
                    })
                }
            }
            return HomeTileAction.mailMenu(
                hasUnread: !inbox.homeUnreadConversations.isEmpty,
                onWrite: { openHomeShortcut(.write) },
                onMarkAllRead: {
                    Task { @MainActor in
                        guard mail.current === inbox else { return }
                        await inbox.markAllReadFromHome()
                        showHomeUndo(inbox)
                    }
                },
                itemActions: itemActions
            )
        case .social:
            return [
                HomeTileAction("New post", systemImage: "plus") {
                    if social == nil { social = makeSocial() }
                    social?.homeRequest = .compose
                    bringUp(.social)
                },
                HomeTileAction("Open Social", systemImage: "person.2") {
                    bringUp(.social)
                },
            ]
        case .photos:
            return HomeTileAction.photosMenu(
                onAddPhotos: { openHomeShortcut(.addPhotos) },
                onAlbums: { openHomeShortcut(.albums) }
            )
        case .contacts:
            #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
            if let contacts, let call = contacts.homeCallback(in: Set(voiceChats.map(\.id))) {
                return HomeTileAction.peopleMenu(
                    callName: call.name,
                    onAddPerson: { openHomeShortcut(.addPerson) },
                    onSecondary: {
                        guard self.contacts === contacts,
                              contacts.homeCallback(in: Set(voiceChats.map(\.id))) == call else { return }
                        AlertRouter.shared.navigateManually()
                        contacts.onCallBack?(call)
                    }
                )
            }
            #endif
            return HomeTileAction.peopleMenu(
                onAddPerson: { openHomeShortcut(.addPerson) },
                onSecondary: {
                    prepareContent()
                    bringUp(.contacts)
                }
            )
        case .weather:
            return [
                HomeShortcut.addPlace.action(open: openHomeShortcut),
                HomeTileAction("Refresh forecast", systemImage: "arrow.clockwise") {
                    Task { await weather?.load() }
                },
            ]
        case .hiking:
            return [
                HomeShortcut.findTrails.action(open: openHomeShortcut),
                HomeShortcut.recordHike.action(open: openHomeShortcut),
            ]
        case .health:
            return HomeTileAction.healthMenu(
                onAddFood: { openHomeShortcut(.addFood) },
                onWorkout: { openHomeShortcut(.workout) }
            )
        case .player:
            return HomeTileAction.musicMenu(
                onPlay: {
                    prepareContent()
                    if let music, music.nowPlaying != nil {
                        music.resumePlayback()
                    } else if let music, let first = music.catalog.tracks.first {
                        Task { await music.play(first, in: music.catalog.tracks) }
                    } else {
                        bringUp(.player)
                    }
                },
                onLiked: { openHomeShortcut(.liked) },
                onUpNext: { openHomeShortcut(.upNext) }
            )
        case .news:
            return HomeTileAction.newsMenu(
                onSaved: { openHomeShortcut(.savedNews) },
                onSearch: { openHomeShortcut(.searchNews) }
            )
        case .clock:
            let preset = clock?.homeMenuPreset
            return HomeTileAction.clockMenu(
                presetName: preset?.name,
                onPreset: {
                    guard let clock, let preset else { return }
                    Task { @MainActor in
                        guard self.clock === clock else { return }
                        await clock.startHomePreset(preset)
                    }
                },
                onNewAlarm: { openHomeShortcut(.newAlarm) },
                onNewTimer: { openHomeShortcut(.newTimer) }
            )
        default:
            return []
        }
    }

    private func wireAccountHooks() {
        messages.placementDefaults = accountDefaults
        guard let account else { return }
        account.unitsDefaults = accountDefaults
        account.unsentOutboxCount = { Outbox.shared.waitingCount }
        account.onSendOutboxFirst = { showingOutbox = true }
        account.ownedGroups = { [weak account] in
            guard let account, case .signedIn(let username) = account.phase else { return nil }
            return groups?.accountDeletionBlockers(for: username)
        }
        account.onCheckOwnedGroups = {
            if groups == nil { prepareContent(tellOwner: false) }
            await groups?.load()
        }
        account.onOpenGroup = { room in
            handoverAfterAccount = room
            showingAccount = false
        }
        account.connectedAccounts = {
            var rows: [ConnectedAccountSummary] = []
            let googleConnected = !(calendar?.googleAccounts.isEmpty ?? true)
                || mail.current.mailbox.outsideAccounts.contains { $0.provider == .gmail }
            rows.append(ConnectedAccountSummary(
                id: "google", name: "Google",
                detail: "Mail, Calendar, Photos, Drive",
                status: googleConnected ? "On" : "Off",
                icon: "globe"
            ))
            let icloudOn = mail.current.mailbox.outsideAccounts.contains { $0.provider == .icloud }
            rows.append(ConnectedAccountSummary(
                id: "icloud", name: "iCloud Mail",
                detail: "App password",
                status: icloudOn ? "On" : "Off",
                icon: "envelope"
            ))
            rows.append(ConnectedAccountSummary(
                id: "spotify", name: "Spotify",
                detail: "Music connection",
                status: music?.connections.contains { $0.provider == .spotify && $0.isConnected } == true ? "On" : "Off",
                icon: "music.note"
            ))
            rows.append(ConnectedAccountSummary(
                id: "bluesky", name: "Bluesky",
                detail: "Temporary feed",
                status: social?.blueskyConnected == true ? "On" : "Off",
                icon: "cloud"
            ))
            return rows
        }
        account.onClearCache = {
            URLCache.shared.removeAllCachedResponses()
        }
    }

    private var currentMessagesCard: MessagesHomeCopy? {
        guard contentSession != nil, messages.phase == .ready else { return nil }
        return MessagesHomeCopy(model: messages, archived: ChatPlacement.archived(accountDefaults),
                                previous: homeSnapshot?.messagesCard)
    }

    private var currentMailCard: MailHomeCopy? {
        guard contentSession != nil, mail.current.phase == .ready else { return nil }
        return MailHomeCopy(model: mail.current)
    }

    /// Modules without a screen yet say so. A module that can't open shows no lines at all, because
    /// the home page is no place to report a key problem. Opening the module does that.
    private var glances: [ModuleID: ModuleGlance] {
        var glances = Dictionary(uniqueKeysWithValues: ModuleEntry.all.map { ($0.id, ModuleGlance(lines: ["Not built yet"], isQuiet: true)) })
        glances[.reader] = reader?.glance
        glances[.calendar] = calendar?.glance
        glances[.web] = web?.glance
        glances[.tasks] = tasks?.glance
        glances[.weather] = weather?.glance
        glances[.clock] = clock?.glance
        glances[.contacts] = contacts?.glance
        glances[.hiking] = hiking?.glance
        glances[.health] = health?.glance
        glances[.news] = news.map { news in
            let titles = news.todayStories.prefix(2).map(\.title)
            return titles.isEmpty ? ModuleGlance(lines: ["Your headlines"], isQuiet: true) : ModuleGlance(lines: Array(titles))
        }
        glances[.ai] = ai?.glance
        glances[.player] = music?.glance
        glances[.social] = social?.glance
        glances[.mail] = normalizedMailGlance
        glances[.groups] = groups?.homeGlance ?? ModuleGlance(lines: ["Groups unavailable"], isQuiet: true)
        glances[.messages] = normalizedMessagesGlance
        glances[.photos] = photos.glance
        // Fall back to encrypted saved snapshot lines ONLY while a module is still loading (never after failure or access loss).
        if contentSession != nil, let saved = homeSnapshot?.linesByModule {
            for (raw, lines) in saved where !lines.isEmpty {
                guard let id = ModuleID(rawValue: raw), FixedHomeLayout.acceptsSavedSnapshot(id) else { continue }
                let stillLoading: Bool = switch id {
                case .reader: reader == nil || reader?.phase == .loading
                case .calendar: calendar == nil || calendar?.phase == .loading
                case .tasks: tasks == nil || tasks?.phase == .loading
                case .messages: messages.phase == .idle || messages.phase == .loading
                case .mail: if case .loading = mail.current.phase { true } else { false }
                case .weather: weather == nil || weather?.phase == .loading
                case .hiking: hiking == nil || hiking?.phase == .loading
                case .health: health == nil || health?.phase == .loading
                case .player: music == nil || music?.phase == .idle || music?.phase == .loading
                case .news: news == nil || (!((news?.hasAttemptedLoad) ?? false) && news?.todayStories.isEmpty == true) || (news?.isLoading == true && news?.todayStories.isEmpty == true)
                case .clock: clock == nil || clock?.phase == .loading
                default: false
                }
                if stillLoading && (glances[id] == nil || glances[id]?.isQuiet == true) {
                    let owner = contentSession?.owner
                    let restoredTargets: [NotificationTarget?] = (homeSnapshot?.lineTargetsByModule?[raw] ?? []).map { target in
                        guard let target else { return nil }
                        if let existingOwner = target.owner, let owner, existingOwner != owner { return nil }
                        return target.owned(by: owner)
                    }
                    glances[id] = ModuleGlance(
                        lines: lines,
                        isQuiet: false,
                        isSaved: true,
                        reference: homeSnapshot?.referencesByModule?[raw],
                        lineTargets: restoredTargets,
                        hero: homeSnapshot?.heroesByModule?[raw]
                    )
                }
            }
        }
        if contentSession != nil,
           (social == nil || (social?.phase == .loading && social?.following.isEmpty == true)),
           homeSnapshot?.socialCard != nil {
            glances[.social] = ModuleGlance(lines: ["Social"], isQuiet: false, isSaved: true)
        }
        return glances
    }

    private var normalizedMailGlance: ModuleGlance? {
        HomeGlanceNormalization.conversation(
            mail.current.glance,
            isReady: mail.current.phase == .ready,
            hasRows: !mail.current.homeConversations(1).isEmpty
        )
    }

    private var normalizedMessagesGlance: ModuleGlance? {
        HomeGlanceNormalization.conversation(
            messages.glance,
            isReady: messages.phase == .ready,
            hasRows: currentMessagesCard?.hasRows == true
        )
    }

    /// Builds the normalized HomeSnapshot from all live models without ever overwriting a tile whose
    /// live model hasn't finished loading yet (HOME-17 / Closing 48).
    private var currentHomeSnapshotContent: HomeSnapshot? {
        #if DEBUG
        if debugLaunch?.state == .empty || debugLaunch?.state == .loading || debugLaunch?.state == .sample { return nil }
        #endif
        guard let session = contentSession, snapshotStore != nil else { return nil }
        return buildHomeSnapshot(session: session).contentCopy
    }

    private func buildHomeSnapshot(session: ContentSession) -> HomeSnapshot {
        let readerReady = reader?.phase == .ready
        let mailReady = mail.current.phase == .ready
        let messagesReady = messages.phase == .ready
        let socialReady: Bool = {
            guard let social else { return false }
            switch social.phase {
            case .ready, .unavailable: return true
            default: return false
            }
        }()
        let calendarReady = calendar?.phase == .ready
        let tasksReady = tasks?.phase == .ready
        let weatherReady = weather?.phase == .ready
        let hikingReady = hiking?.phase == .ready
        let healthReady = health?.phase == .ready
        let musicReady = music?.phase == .ready
        let newsReady = news?.hasAttemptedLoad == true
        let clockReady = clock?.phase == .ready
        let groupsReady = groups?.phase == .ready

        var lines = homeSnapshot?.linesByModule ?? [:]
        var refs = homeSnapshot?.referencesByModule ?? [:]
        var targets = homeSnapshot?.lineTargetsByModule ?? [:]
        var heroes = homeSnapshot?.heroesByModule ?? [:]

        let readyPairs: [(ModuleID, ModuleGlance?)] = [
            (.reader, readerReady ? reader?.glance : nil),
            (.mail, mailReady ? normalizedMailGlance : nil),
            (.messages, messagesReady ? normalizedMessagesGlance : nil),
            (.calendar, calendarReady ? calendar?.glance : nil),
            (.tasks, tasksReady ? tasks?.glance : nil),
            (.weather, weatherReady ? weather?.glance : nil),
            (.hiking, hikingReady ? hiking?.glance : nil),
            (.health, healthReady ? health?.storedHomeGlance : nil),
            (.player, musicReady ? music?.glance : nil),
            (.news, newsReady ? news.map { n in
                let titles = n.todayStories.prefix(2).map(\.title)
                return titles.isEmpty ? ModuleGlance(lines: ["Your headlines"], isQuiet: true) : ModuleGlance(lines: Array(titles))
            } : nil),
            (.clock, clockReady ? clock?.glance : nil),
        ]
        let isModuleReady: [ModuleID: Bool] = [
            .reader: readerReady, .mail: mailReady, .messages: messagesReady,
            .calendar: calendarReady, .tasks: tasksReady, .weather: weatherReady,
            .hiking: hikingReady, .health: healthReady, .player: musicReady,
            .news: newsReady, .clock: clockReady,
        ]
        // Never persist Social feed lines; only the checked public SocialHomeCopy below may persist.
        lines.removeValue(forKey: ModuleID.social.rawValue)
        refs.removeValue(forKey: ModuleID.social.rawValue)
        targets.removeValue(forKey: ModuleID.social.rawValue)
        heroes.removeValue(forKey: ModuleID.social.rawValue)

        var saved = HomeSnapshotLines(lines: lines, references: refs, targets: targets, heroes: heroes)
        for (module, glance) in readyPairs where isModuleReady[module] == true {
            saved.read(glance, for: module, owner: session.owner)
        }

        return HomeSnapshot(
            linesByModule: saved.lines,
            referencesByModule: saved.references.isEmpty ? nil : saved.references,
            lineTargetsByModule: saved.targets.isEmpty ? nil : saved.targets,
            readerCover: readerReady ? reader?.homeCoverCopy : homeSnapshot?.readerCover,
            mailCard: mailReady ? currentMailCard : homeSnapshot?.mailCard,
            messagesCard: messagesReady ? currentMessagesCard : homeSnapshot?.messagesCard,
            socialCard: socialReady ? social?.homeCopy : homeSnapshot?.socialCard,
            calendarCard: calendarReady ? calendar?.homeCopy?.owned(by: session.owner) : homeSnapshot?.calendarCard,
            tasksCard: tasksReady ? tasks?.homeCopy?.owned(by: session.owner) : homeSnapshot?.tasksCard,
            weatherCard: weatherReady ? weather?.homeCopy : homeSnapshot?.weatherCard,
            hikingCard: hikingReady ? hiking?.homeCopy : homeSnapshot?.hikingCard,
            healthCard: healthReady ? health?.storedHomeCopy : homeSnapshot?.healthCard,
            musicCard: musicReady ? music?.homeCopy : homeSnapshot?.musicCard,
            newsCard: newsReady ? news?.homeCopy : homeSnapshot?.newsCard,
            clockCard: clockReady ? clock?.homeCopy : homeSnapshot?.clockCard,
            groupPills: {
                guard groupsReady, let groups else { return homeSnapshot?.groupPills }
                return groups.mergedHomePills(saved: homeSnapshot?.groupPills ?? [])
            }(),
            heroesByModule: saved.heroes.isEmpty ? nil : saved.heroes,
            savedAt: Date()
        )
    }

    private func scheduleHomeSnapshotSave(_ content: HomeSnapshot) {
        let coordinator: HomeSnapshotCoordinator<HomeSnapshot>
        if let existing = homeSnapshotCoordinator {
            coordinator = existing
        } else {
            let created = HomeSnapshotCoordinator<HomeSnapshot>(delay: .seconds(1)) { snapshot in
                persistHomeSnapshot(snapshot)
            }
            created.setInitial(homeSnapshot?.contentCopy)
            homeSnapshotCoordinator = created
            coordinator = created
        }
        coordinator.update(content)
    }

    private func persistHomeSnapshot(_ content: HomeSnapshot) {
        guard let session = contentSession, let store = snapshotStore else { return }
        var snapshot = content
        snapshot.savedAt = Date()
        homeSnapshot = snapshot
        let storeID = ObjectIdentifier(store)
        Task {
            guard self.contentSession == session, self.snapshotStore.map(ObjectIdentifier.init) == storeID else { return }
            try? await store.save(snapshot, key: HomeSnapshot.key)
        }
    }

    private func saveHomeSnapshot() {
        guard let content = currentHomeSnapshotContent else { return }
        scheduleHomeSnapshotSave(content)
    }

    private func saveModuleSnapshot(_ module: ModuleID) {
        #if DEBUG
        if debugLaunch?.state == .empty || debugLaunch?.state == .loading || debugLaunch?.state == .sample { return }
        #endif
        guard let session = contentSession, let store = snapshotStore else { return }
        let storeID = ObjectIdentifier(store)
        switch module {
        case .reader:
            guard let reader else { return }
            let snapshot = ReaderSnapshot(
                items: reader.library.items.filter { !reader.deletedItemIDs.contains($0.id) },
                folders: reader.library.folders.filter { !reader.deletedItemIDs.contains($0.id) },
                opened: reader.library.opened.filter { !reader.deletedItemIDs.contains($0.key) },
                savedAt: Date()
            )
            readerSnapshot = snapshot
            Task {
                guard self.contentSession == session, self.snapshotStore.map(ObjectIdentifier.init) == storeID else { return }
                try? await store.save(snapshot, key: ReaderSnapshot.key)
            }
        case .messages:
            // Apply live archive visibility rules so archived chats never appear in saved copies (#2).
            let visible = ChatPlacement.arrange(
                messages.filtered(""),
                pinned: ChatPlacement.pinned(accountDefaults),
                archived: ChatPlacement.archived(accountDefaults),
                muted: messages.mutedChats
            ).main
            let snapshot = MessagesSnapshot(chats: visible, savedAt: Date())
            messagesSnapshot = snapshot
            Task {
                guard self.contentSession == session, self.snapshotStore.map(ObjectIdentifier.init) == storeID else { return }
                try? await store.save(snapshot, key: MessagesSnapshot.key)
            }
        case .tasks:
            guard let tasks else { return }
            let snapshot = TasksSnapshot(
                tasks: tasks.tasks.filter { !tasks.deletedTaskIDs.contains($0.id) },
                lists: tasks.lists,
                savedAt: Date()
            )
            tasksSnapshot = snapshot
            Task {
                guard self.contentSession == session, self.snapshotStore.map(ObjectIdentifier.init) == storeID else { return }
                try? await store.save(snapshot, key: TasksSnapshot.key)
            }
        case .calendar:
            guard let calendar else { return }
            let snapshot = CalendarSnapshot(
                events: calendar.events.filter { !calendar.deletedEventIDs.contains($0.id) },
                savedAt: Date()
            )
            calendarSnapshot = snapshot
            Task {
                guard self.contentSession == session, self.snapshotStore.map(ObjectIdentifier.init) == storeID else { return }
                try? await store.save(snapshot, key: CalendarSnapshot.key)
            }
        default:
            return
        }
        saveHomeSnapshot()
    }

    /// A module's own view for a big tile. Nil falls back to the lines, which say why it's quiet.
    private func bigTile(_ module: ModuleID, size: TileSize) -> AnyView? {
        switch module {
        case .groups:
            guard let groups else { return nil }
            return AnyView(GroupsHomeTile(model: groups, size: size) { homeGroup = $0 })
        case .reader:
            guard let reader, reader.glance?.isQuiet == false else { return nil }
            return AnyView(ReaderHomeTile(model: reader, size: size) { bringUp(.reader) })
        case .calendar:
            if calendar == nil || calendar?.phase == .loading,
               let session = contentSession,
               let copy = homeSnapshot?.calendarCard {
                return AnyView(SavedCalendarHomeTile(copy: copy, owner: session.owner) { target in
                    guard contentSession == session else { return }
                    prepareContent()
                    _ = AlertRouter.shared.request(target)
                })
            }
            guard let calendar, calendar.glance != nil else { return nil }
            return AnyView(CalendarHomeTile(model: calendar, size: size) { bringUp(.calendar) })
        case .web:
            guard let web, web.glance != nil else { return nil }
            return AnyView(WebHomeTile(model: web, size: size) { bringUp(.web) })
        case .tasks:
            if tasks == nil || tasks?.phase == .loading,
               let session = contentSession,
               let copy = homeSnapshot?.tasksCard {
                return AnyView(SavedTasksHomeTile(copy: copy, owner: session.owner) { target in
                    guard contentSession == session else { return }
                    prepareContent()
                    _ = AlertRouter.shared.request(target)
                })
            }
            guard let tasks, tasks.phase == .ready else { return nil }
            return AnyView(TasksHomeTile(model: tasks, size: size, onOpen: { bringUp(.tasks) }, onQuickAdd: { quickAddingTask = true }))
        case .clock:
            if clock == nil || clock?.phase == .loading,
               let copy = homeSnapshot?.clockCard {
                return AnyView(SavedClockHomeTile(copy: copy) {
                    bringUp(.clock)
                })
            }
            guard let clock, clock.phase == .ready else { return nil }
            return AnyView(ClockHomeTile(model: clock, size: size) { bringUp(.clock) })
        case .weather:
            if weather == nil || weather?.phase == .loading,
               let copy = homeSnapshot?.weatherCard {
                return AnyView(SavedWeatherHomeTile(copy: copy))
            }
            guard let weather, weather.phase == .ready else { return nil }
            return AnyView(WeatherHomeTile(model: weather, size: size) { bringUp(.weather) })
        case .contacts:
            guard let contacts, contacts.phase == .ready else { return nil }
            return AnyView(ContactsHomeTile(model: contacts, size: size) { bringUp(.contacts) })
        case .news:
            if (news == nil || (news?.hasAttemptedLoad == false && news?.todayStories.isEmpty == true) || (news?.isLoading == true && news?.todayStories.isEmpty == true)),
               let copy = homeSnapshot?.newsCard {
                return AnyView(SavedNewsHomeTile(copy: copy) { ref in
                    show(ref)
                })
            }
            guard let news else { return nil }
            return AnyView(NewsHomeTile(model: news, size: size) { ref in
                guard self.news === news else { return }
                show(ref)
            })
        case .hiking:
            if hiking == nil || hiking?.phase == .loading,
               let copy = homeSnapshot?.hikingCard {
                return AnyView(SavedHikingHomeTile(copy: copy) { id in
                    if let id { hiking?.requestedItem = id }
                    bringUp(.hiking)
                })
            }
            guard let hiking, hiking.phase == .ready else { return nil }
            return AnyView(HikingHomeTile(model: hiking, size: size) { bringUp(.hiking) })
        case .health:
            if health == nil || health?.phase == .loading,
               let copy = homeSnapshot?.healthCard {
                return AnyView(SavedHealthHomeTile(copy: copy))
            }
            guard let health, health.phase == .ready else { return nil }
            return AnyView(HealthHomeTile(model: health, size: size))
        case .ai:
            guard let ai, ai.phase == .ready || ai.phase == .thinking else { return nil }
            return AnyView(AIHomeTile(model: ai, size: size) { bringUp(.ai) })
        case .player:
            if (music == nil || music?.phase == .idle || music?.phase == .loading),
               let copy = homeSnapshot?.musicCard {
                let savedTrackID = copy.trackID
                let onPlay: (@MainActor @Sendable () -> Void)? = savedTrackID.map { id in
                    { @MainActor in playSavedMusicTrack(id) }
                }
                return AnyView(SavedMusicHomeTile(copy: copy, onOpen: {
                    if let trackID = copy.trackID { music?.requestOpenPlayer(trackID: trackID) }
                    bringUp(.player)
                }, onPlay: onPlay))
            }
            guard let music, music.phase == .ready else { return nil }
            return AnyView(MusicHomeTile(model: music, size: size) { bringUp(.player) })
        case .mail:
            if case .loading = mail.current.phase, let session = contentSession,
               let glance = glances[.mail], glance.isSaved {
                let copy = homeSnapshot?.mailCard ?? MailHomeCopy(legacy: glance)
                return AnyView(SavedMailHomeTile(copy: copy, owner: session.owner) { target in
                    guard contentSession == session else { return }
                    prepareContent()
                    _ = AlertRouter.shared.request(target)
                })
            }
            guard mail.current.phase == .ready else { return nil }
            return AnyView(MailHomeTile(model: mail.current, size: size) { bringUp(.mail) })
        case .messages:
            if messages.phase == .idle || messages.phase == .loading, let session = contentSession,
               let glance = glances[.messages], glance.isSaved {
                let archived = ChatPlacement.archived(accountDefaults)
                let stored = homeSnapshot?.messagesCard ?? MessagesHomeCopy(legacy: glance, archived: archived)
                let copy = stored.excluding(archived, muted: messages.mutedChats, removed: messages.removedRooms.union(ChatPlacement.deleted(accountDefaults)).union(messages.pendingDeletedChats))
                return AnyView(MessagesHomeTile(model: messages, saved: copy, owner: session.owner) { target in
                    guard contentSession == session else { return }
                    prepareContent()
                    _ = AlertRouter.shared.request(target)
                })
            }
            guard messages.phase == .ready else { return nil }
            return AnyView(MessagesHomeTile(model: messages, size: size, previous: homeSnapshot?.messagesCard) { bringUp(.messages) })
        case .photos:
            // Signing out shows nothing at once, before the library is closed. Only signing out: the
            // account's phase stays loading after a launch until the Account screen is opened, and the
            // library here already belongs to the device's owner. While the library opens, the tile says so.
            if case .signedOut = account?.phase { return nil }
            return AnyView(PhotosHomeTile(model: photos, size: size) { bringUp(.photos) })
        case .social:
            #if DEBUG
            if debugLaunch?.state == .sample, let social {
                return AnyView(SocialHomeTile(model: social, size: size) { bringUp(.social) })
            }
            #endif
            if contentSession != nil,
               (social == nil || (social?.phase == .loading && social?.following.isEmpty == true)),
               let copy = homeSnapshot?.socialCard {
                return AnyView(SavedSocialHomeTile(copy: copy) { bringUp(.social) })
            }
            guard let social, case .signedIn = account?.phase else { return nil }
            return AnyView(SocialHomeTile(model: social, size: size) { bringUp(.social) })
        default:
            return nil
        }
    }

    /// What a line of a tile opens. When showing a saved snapshot line while the module is still loading,
    /// routes the persisted `NotificationTarget` through `AlertRouter`'s late-arrival handler (HOME-06/18).
    private func lineLink(_ module: ModuleID, _ line: Int) -> (@MainActor () -> Void)? {
        if let saved = glances[module], saved.isSaved,
           saved.lineTargets.indices.contains(line),
           let target = saved.lineTargets[line]?.owned(by: contentSession?.owner) {
            return {
                prepareContent()
                _ = AlertRouter.shared.request(target)
            }
        }
        switch module {
        case .reader:
            guard let id = reader?.glanceItem(at: line) else { return nil }
            return {
                reader?.requestedItem = id
                bringUp(.reader)
            }
        case .tasks:
            guard let id = tasks?.glanceTask(at: line) else { return nil }
            return {
                tasks?.requestedTask = id
                bringUp(.tasks)
            }
        case .calendar:
            guard let target = calendar?.glanceTarget(at: line) else { return nil }
            return {
                calendar?.request(target)
                bringUp(.calendar)
            }
        case .web:
            guard let bookmark = web?.glanceBookmark(at: line) else { return nil }
            return {
                web?.openFromHome(bookmark)
                bringUp(.web)
            }
        case .messages:
            guard let chat = messages.glanceChat(at: line) else { return nil }
            return {
                messages.requestedChat = chat
                bringUp(.messages)
            }
        case .mail:
            guard let id = mail.current.glanceConversation(at: line) else { return nil }
            return {
                mail.current.requestFromHome(id)
                bringUp(.mail)
            }
        default:
            return nil
        }
    }

    private var contentSession: ContentSession? {
        guard case .signedIn(let username) = account?.phase, username == followedUsername,
              !closingContent, !contentKeys.isMoving, let followedAccount,
              followedAccount == SignedInAccount.shared.id else { return nil }
        return ContentSession(owner: followedAccount, revision: contentRevision)
    }

    /// The share sheet's item, shown only on the screen that staged it, in the same session.
    private func shareBinding(presenter: ModuleID?, revision: UUID, stagedID: PendingChatShare.ID?) -> Binding<PendingChatShare?> {
        Binding(get: {
            guard open == presenter, let shareRequest,
                  shareRequest.canPresent(session: contentSession, presenter: presenter) else { return nil }
            return shareRequest
        }, set: { value in
            guard open == presenter, contentRevision == revision, shareRequest?.id == stagedID else { return }
            shareRequest = value
        })
    }

    /// Ask Totality's item, shown only on the screen that asked, in the same session.
    private func askBinding(presenter: ModuleID?, revision: UUID, stagedID: AskTotalityTarget.ID?) -> Binding<AskTotalityTarget?> {
        Binding(get: {
            open == presenter && contentRevision == revision ? askTarget : nil
        }, set: { value in
            guard open == presenter, contentRevision == revision, askTarget?.id == stagedID else { return }
            if let value { askTarget = value } else { clearAsk() }
        })
    }

    private func clearShareAndAsk() {
        shareRequest = nil
        clearAsk()
    }

    private func clearAsk() {
        if askTarget != nil {
            ai?.stopThinking()
            ai?.discardEphemeralAnswers()
        }
        askTarget = nil
    }

    private func clearContentPresentations() {
        contentRevision = UUID()
        clearShareAndAsk()
        searchModel?.reset()
        searchModel = nil
        dismissedGroupInvites = []
        calendarPresentation = nil
        messages.clearAppointmentRequest()
        pendingGPX = nil
        pendingOpen = nil
        pendingNewsRef = nil
        pendingCreate = nil
        newTaskRequest = nil
        newsOpenRequest = UUID()
        taskSourceRequest = UUID()
        messages.clearContactDraft()
        mail.current.requestedContactCopy = nil
        showsUnavailableArticle = false
        homeChatNotice = nil
        #if os(iOS)
        audioModuleAfterDismiss = nil
        #endif
        hiking?.cancelImports()
    }

    private func stageShare(_ request: ShareRequest, from presenter: ModuleID) {
        guard open == presenter, let session = contentSession else { return }
        shareRequest = PendingChatShare(request: request, session: session, presenter: presenter)
    }

    /// Hands a .gpx file to Hiking, which opens its import preview. Nothing is saved until the person saves.
    private func deliverGPX() {
        guard let pendingGPX else { return }
        guard let file = pendingGPX.file(for: contentSession) else {
            self.pendingGPX = nil
            return
        }
        prepareContent()
        guard let hiking else { return }
        self.pendingGPX = nil
        hiking.pendingImport = file
        bringUp(.hiking)
    }

    #if os(iOS)
    /// One function that turns a Messages room that belongs elsewhere (shared list, doc, feed, group,
    /// invitation, or layer) into its owning module's target before opening it the ordinary way.
    private func resolveRoomTarget(_ target: NotificationTarget) async -> NotificationTarget? {
        guard target.module == .messages, target.kind == "chat" else { return nil }
        guard let place = await messages.placeElsewhere(of: target.item) else { return nil }
        switch place {
        case .module(let module):
            let kind = module == .reader ? "sharedDoc" : "room"
            return NotificationTarget(module: module, kind: kind, item: target.item, owner: target.owner, event: target.event, thread: target.thread, call: target.call)
        case .groupInvite:
            return NotificationTarget(module: .groups, kind: "invite", item: target.item, owner: target.owner, event: target.event, thread: target.thread, call: target.call)
        case .groupChannel:
            return NotificationTarget(module: .groups, kind: "part", item: target.item, owner: target.owner, event: target.event, thread: target.thread, call: target.call)
        case .group:
            return NotificationTarget(module: .groups, kind: "group", item: target.item, owner: target.owner, event: target.event, thread: target.thread, call: target.call)
        case .chat, .request, .missing:
            return nil
        }
    }

    private func openRequestedNotificationIfReady() {
        guard !launching, let session = contentSession else { return }
        let hub = NotificationHub.shared
        // Monitoring alerts open Activity directly (cause 13) and cancel any earlier waiting alert.
        if hub.requestedActivity {
            hub.requestedActivity = false
            AlertRouter.shared.navigateManually()
            showingActivity = true
            return
        }
        let router = AlertRouter.shared
        messages.onManualNavigation = { AlertRouter.shared.cancel() }
        router.roomResolver = { target in
            await resolveRoomTarget(target)
        }
        router.shouldPresentArriving = { target in
            guard target.module == .messages,
                  let event = target.event, !event.isEmpty else { return false }
            let roomKnown = messages.chats.contains(where: { $0.id == target.item })
                || messages.managedChats[target.item] != nil
            return roomKnown && messages.openedChat != target.item && messages.requestedChat != target.item
        }
        router.onCancel = { target in
            switch target.module {
            case .messages:
                messages.requestedChat = nil
                messages.searchTarget = nil
                messages.openAtFirstUnreadChat = nil
            case .groups:
                if target.kind == "part" || groups?.requestedChannelEvent != nil {
                    messages.searchTarget = nil
                    messages.requestedChat = nil
                }
                groups?.requestedInviteRoom = nil
                groups?.requestedCalendarEvent = nil
                groups?.requestedChannelEvent = nil
            case .reader:
                reader?.requestedItem = nil
                reader?.shared?.requestedLinkedRoom = nil
            case .tasks:
                tasks?.dismissRequestedTask()
                tasks?.requestedSharedRoom = nil
            case .calendar:
                calendar?.dismissRequestedHit()
            case .mail:
                mail.current.dismissRequestedMessage()
                mail.current.requestedConversation = nil
            case .social:
                social?.requestedPost = nil
                social?.requestedProfile = nil
                social?.requestedComment = nil
                social?.requestedFollowRequest = nil
                social?.requestedSharedRoom = nil
            case .weather:
                weather?.dismissRequestedAlert()
            case .clock:
                clock?.clearRequestedDestination()
            case .health:
                _ = health?.takeRequestedGoal()
            case .ai:
                ai?.requestedReminder = nil
            default:
                break
            }
        }
        router.onPresent = { target in
            guard contentSession == session else { return }
            #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
            if messages.targetsCallHistory(target) {
                if AlertRouter.shared.current?.state == .arriving { voiceCalls.highlightedCallID = nil }
                bringUp(.calls, fromAlert: true)
                return
            }
            #endif
            if target.module == .groups {
                if groups == nil { groups = makeGroups() }
                if let groups {
                    let room = groups.latestRoom(target.item)
                    if let channelEvent = groups.requestedChannelEvent {
                        groups.requestedChannelEvent = nil
                        messages.searchTarget = (room: channelEvent.room, event: channelEvent.event, thread: target.thread)
                        messages.requestedChat = channelEvent.room
                        bringUp(.messages, fromAlert: true)
                        return
                    }
                    if let calEvent = groups.requestedCalendarEvent {
                        homeGroup = calEvent.group
                        open = nil
                        return
                    }
                    if groups.requestedInviteRoom != nil {
                        homeGroup = nil
                        groups.answeringInvites = true
                        open = nil
                        return
                    }
                    if let group = groups.groups.first(where: { $0.room == room || $0.docs.contains { $0.room == room } }) {
                        homeGroup = group.room
                        open = nil
                    } else if groups.invites.contains(where: { $0.room == room || $0.room == target.item }) {
                        homeGroup = nil
                        groups.answeringInvites = true
                        open = nil
                    }
                }
                return
            }
            // For an arriving Messages alert with an exact event ID, open the known chat immediately
            // so its live timeline loads and triggers retry once the target event arrives.
            if target.module == .messages, let event = target.event, !event.isEmpty,
               messages.chats.contains(where: { $0.id == target.item }) {
                messages.searchTarget = (room: target.item, event: event, thread: target.thread)
                messages.requestedChat = target.item
            }
            if target.module == .social, social == nil { social = makeSocial() }
            if target.module != .social, target.module != .messages { prepareContent() }
            bringUp(target.module, fromAlert: true)
        }
        if let target = router.current?.target {
            switch target.module {
            case .social: if social == nil { social = makeSocial() }
            case .mail, .tasks, .weather, .clock, .reader, .ai, .health, .calendar: prepareContent()
            case .messages: if hub.sources[.messages] == nil { NotificationsSetup.connectMessages(messages) }
            case .groups:
                if groups == nil { groups = makeGroups() }
                if let groups { router.register(groups) }
            default: break
            }
        }
        hub.activate(owner: session.owner)
    }
    #endif

    /// Opens what an activity row is about: through the hub for modules that open a single item,
    /// otherwise the module itself.
    private func openActivityTarget() {
        guard let target = activityTarget else { return }
        activityTarget = nil
        if target.module == .groups, [GroupsModel.docRequestTarget, GroupsModel.docAnswerTarget].contains(target.kind) {
            if groups == nil { groups = makeGroups() }
            homeGroup = groups?.group(target.event ?? "")?.room ?? target.event
            open = nil
            groups?.openDocAccess(target)
            return
        }
        let routed: Set<ModuleID> = [.social, .mail, .calendar, .tasks, .weather, .clock, .messages, .groups, .reader, .ai, .health]
        if routed.contains(target.module), target.owner != nil {
            Task { await NotificationHub.shared.respond(to: target, action: nil, text: nil) }
            return
        }
        if target.module != .social, target.module != .messages { prepareContent() }
        bringUp(target.module)
    }

    private func closeModule() {
        open = nil
        AlertRouter.shared.navigateManually()
    }

    private func playSavedMusicTrack(_ trackID: UUID) {
        prepareContent()
        music?.requestPlayWhenReady(trackID)
        bringUp(.player)
    }

    private func bringUp(_ module: ModuleID, fromAlert: Bool = false, alreadyTimed: Bool = false) {
        if !fromAlert { AlertRouter.shared.navigateManually() }
        if !alreadyTimed { AppTiming.shared.begin(module: module) }
        recentModule = module
        if showingSearch {
            pendingOpen = module
            showingSearch = false
        } else {
            open = module
        }
    }

    #if DEBUG
    /// Routes a full `#if DEBUG` `module:kind:id` launch target into its owning model.
    /// Returns true when the helper already presented its own destination (so callers must not overwrite `open`).
    @discardableResult
    private func routeDebugContentTarget(_ target: (module: ModuleID, kind: String?, id: String?)) -> Bool {
        if target.module == .hiking, target.kind == "recovery" {
            let start = Date().addingTimeInterval(-1400)
            let draft = RecordingDraft(
                startedAt: start,
                updatedAt: Date().addingTimeInterval(-20),
                segments: [[
                    GeoPoint(latitude: 40.790, longitude: -111.890, elevation: 1400),
                    GeoPoint(latitude: 40.796, longitude: -111.894, elevation: 1580),
                ]],
                movingSeconds: 1320
            )
            hiking?.setDebugRecoverable(draft)
            return false
        }
        if target.module == .player, target.kind == "uploads" {
            music?.showingConnections = true
            return false
        }
        if target.module == .clock, target.kind == "alarms" {
            clock?.requestedTab = .alarms
            return false
        }
        if target.module == .ai, target.kind == "model" {
            ai?.debugOpenModel = true
            return false
        }
        if target.module == .contacts, requestedDebugLaunch?.state == .sample {
            return ContactsModel.routeSampleSettings(page: debugLaunch?.scrollPosition, model: contacts) {
                showingContactsSettingsDebug = true
            }
        }
        guard let id = target.id, !id.isEmpty else { return false }
        switch target.module {
        case .messages:
            if target.kind == "request" {
                messages.requestedRequestID = id
            } else {
                messages.requestedChat = id
            }
            return false
        case .reader:
            if let uuid = UUID(uuidString: id) { reader?.requestedItem = uuid }
            return false
        case .tasks:
            if target.kind == "room" {
                tasks?.requestedSharedRoom = id
            } else if let uuid = UUID(uuidString: id) {
                tasks?.requestedTask = uuid
            }
            return false
        case .calendar:
            calendar?.requestedHit = SearchHit(module: .calendar, itemID: id, title: "")
            return false
        case .social:
            if target.kind == "room" {
                social?.requestedSharedRoom = id
            } else if target.kind == "profile" {
                social?.requestedProfile = id
            } else if let uuid = UUID(uuidString: id) {
                social?.requestedPost = uuid
            }
            return false
        case .groups:
            if target.kind == "invite" {
                groups?.requestedInviteRoom = id
                groups?.answeringInvites = true
                return true
            } else if target.kind == "part" {
                messages.requestedChat = id
                open = .messages
                return true
            } else {
                homeGroup = id
                return true
            }
        case .mail:
            if let uuid = UUID(uuidString: id) {
                mail.current.requestFromSearch(uuid)
            }
            return false
        case .clock:
            if target.kind == "timers" { clock?.requestedTab = .timers }
            else if target.kind == "alarms" { clock?.requestedTab = .alarms }
            return false
        case .weather:
            weather?.requestedAlert = id
            return false
        case .health:
            if let kind = target.kind, let health {
                Task { _ = await health.open(NotificationTarget(module: .health, kind: kind, item: id), request: UUID()) }
            }
            return false
        case .ai:
            ai?.requestedReminder = id
            return false
        case .contacts:
            return false
        default:
            return false
        }
    }

    private func applyMailFixture(_ launch: DebugScreenLaunch) {
        guard launch.module == .mail else { mail.current.applyDebugSample(); return }
        switch requestedDebugLaunch?.state {
        case .empty: mail.current.applyDebugMailboxState(.ready)
        case .failed: mail.current.applyDebugSavedInbox(failed: true)
        case .offline: mail.current.applyDebugSavedInbox(failed: false)
        case .loading: mail.current.applyDebugMailboxState(.loading(nil))
        default:
            mail.current.applyDebugListPage(launch.scrollPosition)
            if let page = launch.scrollPosition, ["search", "select", "trash", "read", "write", "settings"].contains(page) {
                DebugSampleAssets.page = nil
            }
        }
    }

    /// Feeds a `-show NAME -as STATE` launch flag straight into the real model (no overlays).
    private func applyDebugState(_ launch: DebugScreenLaunch) {
        // After the sample below, every time it's applied.
        defer {
            if launch.module == .groups {
                let page = launch.scrollPosition ?? "group"
                if page == "gchat" {
                    messages.managedChats["sample-gchat"] = "#general"
                    messages.managedDetails["sample-gchat"] = "Trail Crew"
                    messages.requestedChat = "sample-gchat"
                    bringUp(.messages)
                } else if DebugGroupsPreview.samplePages.contains(page) {
                    DebugGroupsPreview.pageState = requestedDebugLaunch?.state.rawValue ?? launch.state.rawValue
                    if groupPageDebug == nil { groupPageDebug = DebugGroupPage(id: page) }
                } else if page == documentPage, let request = requestedDebugLaunch {
                    DebugSampleAssets.page = page
                    if debugDocument == nil {
                        debugDocument = DebugGroupsPreview.documentModel(
                            page: page, state: request.state.rawValue, host: ReaderGroupDocHost())
                    }
                } else {
                    if ["gfile", "comments", "m-comment", "gmarks", "gread"].contains(page) {
                        DebugSampleAssets.page = page
                        groups?.docHosts[.reader] = ReaderGroupDocHost()
                    }
                    groups?.docHosts[.list] = TasksGroupDocHost()
                    if groups?.debugListHistory == nil { groups?.debugListHistory = try? TasksSample.packingHistory() }
                    groups?.docHosts[.database] = DatabaseGroupDocHost()
                    if groups?.debugDatabaseHistory == nil { groups?.debugDatabaseHistory = try? DatabaseSample.gardenHistory() }
                    groups?.applyDebugDocs(state: (requestedDebugLaunch?.state ?? launch.state).rawValue, page: page)
                }
            }
        }
        if launch.state == .sample, let facesPath = launch.facesPath {
            DebugSampleAssets.facesFolder = URL(fileURLWithPath: facesPath)
        }
        switch launch.state {
        case .normal, .offline:
            // `.offline` flows through `effectiveIsOffline` -> `@Environment(\.isOffline)`
            break
        case .sample:
            DebugSampleAssets.isSample = true
            DebugSampleAssets.page = launch.scrollPosition
            reader?.applyDebugSample(at: launch.module == .reader ? launch.scrollPosition : nil,
                                     showsFrontPage: launch.module == .reader,
                                     bookState: requestedDebugLaunch?.state.rawValue ?? "sample")
            messages.applyDebugSample(page: launch.module == .messages ? launch.scrollPosition : nil)
            if launch.module == .messages && requestedDebugLaunch?.state == .failed { messages.markRefreshFailed() }
            calendar?.applyDebugSample()
            if launch.module == .calendar {
                calendar?.applyDebugRoute(launch.scrollPosition, state: requestedDebugLaunch?.state.rawValue ?? "sample")
                if requestedDebugLaunch?.state == .failed { calendar?.markRefreshFailed() }
            }
            if launch.module == .tasks {
                if taskSample == nil {
                    taskSample = TasksSample(page: launch.scrollPosition, state: requestedDebugLaunch?.state.rawValue ?? "sample")
                }
            } else {
                tasks?.applyDebugSample()
            }
            applyMailFixture(launch)
            if social == nil { social = makeSocial() }
            if launch.scrollPosition?.hasPrefix("progress-") == true { ProgressJobs.shared.applyDebug(launch.scrollPosition ?? "") }
            photos.applyDebugSample()
            if launch.module == .photos { photos.applyDebugRoute(launch.scrollPosition) }
            if launch.module == .contacts {
                contacts?.applyPeopleFixture(state: requestedDebugLaunch?.state.rawValue ?? "sample",
                                             page: launch.scrollPosition)
            } else {
                contacts?.applyDebugSample()
            }
            if launch.module == .calls {
                callsListOverride = CallsListState.fixture(requestedDebugLaunch?.state.rawValue)
                if callsListOverride == nil { contacts?.applyDebugCalls() }
            }
            weather?.applyDebugSample(at: launch.module == .weather ? launch.scrollPosition : nil)
            hiking?.applyDebugSample(at: launch.module == .hiking ? launch.scrollPosition : nil)
            health?.applyDebugSample(at: launch.module == .health ? launch.scrollPosition : nil)
            music?.applyDebugSample()
            news?.applyDebugSample(at: launch.module == .news ? launch.scrollPosition : nil)
            clock?.applyDebugSample(at: launch.module == .clock ? launch.scrollPosition : nil)
            groups?.applyDebugSample()
            // First time, loading, offline and couldn't load: each front page's own state, over the sample.
            if let requested = requestedDebugLaunch?.state, [.empty, .loading, .failed, .offline].contains(requested) {
                switch launch.module {
                case .clock: clock?.applyDebugState(requested.rawValue)
                case .weather: weather?.applyDebugState(requested.rawValue)
                case .hiking: hiking?.applyDebugState(requested.rawValue)
                case .health: health?.applyDebugState(requested.rawValue)
                case .news: news?.applyDebugState(requested.rawValue)
                default: break
                }
            }
            // Light up the clay unread dot on the bell in sample mode (matches approved mockup).
            DebugSampleAssets.activityUnreadOverride = 2
        case .empty:
            switch launch.module {
            case .reader: reader?.skipsAutomaticLoad = true; reader?.applyEmptyReadyState()
            case .tasks: tasks?.skipsAutomaticLoad = true; tasks?.applyEmptyReadyState()
            case .calendar: calendar?.skipsAutomaticLoad = true; calendar?.applyEmptyReadyState()
            case .mail: mail.current.applyDebugMailboxState(.ready)
            case .messages: messages.skipsAutomaticLoad = true; messages.applyEmptyReadyState()
            case .clock: clock?.applyDebugState("empty")
            default: break
            }
        case .failed:
            switch launch.module {
            case .reader:
                reader?.skipsAutomaticLoad = true
                reader?.applySavedLibrary(readerSnapshot?.items ?? [], folders: readerSnapshot?.folders ?? [],
                                          opened: readerSnapshot?.opened ?? [:],
                                          hero: homeSnapshot?.heroesByModule?[ModuleID.reader.rawValue],
                                          cover: homeSnapshot?.readerCover)
                reader?.markRefreshFailed()
            case .tasks:
                tasks?.skipsAutomaticLoad = true
                tasks?.applySavedSnapshot(tasks: tasksSnapshot?.tasks ?? [], lists: tasksSnapshot?.lists ?? [])
                tasks?.markRefreshFailed()
            case .mail: mail.current.applyDebugMailboxState(.failed)
            case .messages:
                messages.skipsAutomaticLoad = true
                messages.applySavedChats(messagesSnapshot?.chats ?? [], archived: ChatPlacement.archived(accountDefaults))
                messages.markRefreshFailed()
            case .clock: clock?.applyDebugState("failed")
            default: break
            }
        case .loading:
            switch launch.module {
            case .reader: reader?.skipsAutomaticLoad = true
            case .tasks: tasks?.skipsAutomaticLoad = true
            case .calendar: calendar?.skipsAutomaticLoad = true
            case .mail: mail.current.applyDebugMailboxState(.loading(nil))
            case .messages: messages.skipsAutomaticLoad = true
            case .clock: clock?.applyDebugState("loading")
            default: break
            }
        }
        if launch.module == .photos, launch.state != .normal, launch.state != .sample {
            photos.applyDebugState(launch.state.rawValue)
        }
        if launch.module == .player, launch.state != .normal {
            music?.applyDebugRoute(launch.scrollPosition, state: launch.state.rawValue)
        }
        if launch.module == .web {
            let asked = launch.state == .sample ? requestedDebugLaunch?.state ?? launch.state : launch.state
            web?.applyDebugState(launch.scrollPosition, state: asked.rawValue)
        }
    }
    #endif

    /// `-show ai -at asklog` draws the activity log over made-up entries in memory.
    private var showsDebugAskLog: Bool {
        #if DEBUG
        guard let request = requestedDebugLaunch, request.module == .ai, request.scrollPosition == "asklog" else { return false }
        AIActivityView.useDebugSample(state: request.state.rawValue)
        return true
        #else
        return false
        #endif
    }

    /// `-show ai -at ask-do` and `ask-all` draw made-up cards; nothing behind them runs.
    private var debugAskPage: Bool {
        #if DEBUG
        AIHomeView.useDebugSample(page: requestedDebugLaunch?.module == .ai ? requestedDebugLaunch?.scrollPosition ?? "ask" : nil,
                                  state: requestedDebugLaunch?.state.rawValue ?? "sample")
        #endif
        return true
    }

    private func contentMessage(onClose: @escaping () -> Void) -> some View {
        let problem = contentProblem ?? .keyUnavailable
        return ModuleMessage(
            systemImage: problem == .signedOut ? "person.crop.circle" : "lock.slash", title: problem.title, detail: problem.detail,
            onSignIn: problem == .signedOut ? { showingAccount = true } : nil, onClose: onClose
        )
    }

    private func prepareContent(tellOwner: Bool = true) {
        guard reader == nil else { return }
        guard !contentKeys.isMoving else {
            contentProblem = .keyUnavailable
            return
        }
        do {
            let groupModel = makeGroups()
            VoicePlaybackController.shared.audioFocus = audioFocus
            let content = try ContentSetup.makeModels(
                groupEvents: groupModel, groupTranscript: groupModel?.transcriptSource,
                syncedBlocks: { [weak groupModel] in groupModel },
                groupName: { [weak groupModel] room in groupModel?.groups.first { $0.docs.contains { $0.room == room } }?.name },
                audioFocus: audioFocus, photoLibrary: { [photosWiring] in photosWiring.library },
                mailRefresh: { @MainActor [mail] in await mail.current.refresh() },
                refresh: { [refreshers] module in await refreshers.refresh(module) }
            )
            groupModel?.transcript = content.registry.groupTranscript
            snapshotStore = content.snapshots
            groupModel?.snapshotStore = content.snapshots
            social?.accountID = SignedInAccount.shared.id
            social?.snapshotStore = content.snapshots
            // What was approved offline goes even if Social isn't opened.
            Task { @MainActor [store = content.snapshots, account = SignedInAccount.shared.id] in
                if social == nil, let store, let account, await SocialModel.hasWaiting(in: store, account: account), social == nil {
                    social = makeSocial()
                }
                await social?.restoreSaved()
                await social?.drainWaiting()
            }
            // On its own, so Groups opens whatever else is still being read.
            if let groupModel { Task { await groupModel.restoreSaved(); await groupModel.drainWaiting() } }
            if let store = content.snapshots, let expectedSession = contentSession {
                let expectedStoreID = ObjectIdentifier(store)
                let fastHome = Task { @MainActor () -> HomeSnapshot? in
                    let loadedHome = await store.load(HomeSnapshot.self, key: HomeSnapshot.key)
                    guard !Task.isCancelled, self.contentSession == expectedSession,
                          self.snapshotStore.map(ObjectIdentifier.init) == expectedStoreID else { return nil }
                    if let loadedHome { self.homeSnapshot = loadedHome }
                    return loadedHome
                }
                homeSnapshotRead = Task { @MainActor in _ = await fastHome.value }
                snapshotRead = Task { @MainActor in
                    let loadedHome = await fastHome.value
                    let loadedReader = await store.load(ReaderSnapshot.self, key: ReaderSnapshot.key)
                    let loadedMessages = await store.load(MessagesSnapshot.self, key: MessagesSnapshot.key)
                    let loadedTasks = await store.load(TasksSnapshot.self, key: TasksSnapshot.key)
                    let loadedCalendar = await store.load(CalendarSnapshot.self, key: CalendarSnapshot.key)
                    // Verify originating session AND exact store instance before publishing snapshots.
                    guard !Task.isCancelled, self.contentSession == expectedSession,
                          self.snapshotStore.map(ObjectIdentifier.init) == expectedStoreID else { return }
                    self.readerSnapshot = loadedReader
                    self.messagesSnapshot = loadedMessages
                    self.tasksSnapshot = loadedTasks
                    self.calendarSnapshot = loadedCalendar
                    #if DEBUG
                    if debugLaunch?.state == .loading || debugLaunch?.state == .empty || debugLaunch?.state == .sample { return }
                    #endif
                    if let copy = loadedHome?.socialCard {
                        if social == nil { social = makeSocial() }
                        social?.restoreHomeCopy(copy)
                    }
                    let readerKey = ModuleID.reader.rawValue
                    if let reader = self.reader, loadedReader != nil || loadedHome?.linesByModule[readerKey] != nil {
                        await reader.restoreHomeLibrary(
                            items: loadedReader?.items, folders: loadedReader?.folders ?? [], opened: loadedReader?.opened,
                            hero: loadedHome?.heroesByModule?[readerKey], cover: loadedHome?.readerCover
                        )
                        guard !Task.isCancelled, self.reader === reader, self.contentSession == expectedSession,
                              self.snapshotStore.map(ObjectIdentifier.init) == expectedStoreID else { return }
                    }
                    if let loadedMessages {
                        self.messages.applySavedChats(loadedMessages.chats, archived: ChatPlacement.archived(accountDefaults))
                    }
                    if let loadedTasks {
                        self.tasks?.applySavedSnapshot(tasks: loadedTasks.tasks, lists: loadedTasks.lists)
                    } else if loadedHome?.linesByModule[ModuleID.tasks.rawValue] != nil {
                        await self.tasks?.restoreHomeTasks()
                        guard !Task.isCancelled, self.contentSession == expectedSession,
                              self.snapshotStore.map(ObjectIdentifier.init) == expectedStoreID else { return }
                    }
                    if let loadedCalendar {
                        self.calendar?.applySavedEvents(loadedCalendar.events)
                    } else if loadedHome?.linesByModule[ModuleID.calendar.rawValue] != nil {
                        await self.calendar?.restoreHomeEvents()
                        guard !Task.isCancelled, self.contentSession == expectedSession,
                              self.snapshotStore.map(ObjectIdentifier.init) == expectedStoreID else { return }
                    }
                    #if DEBUG
                    if let debugLaunch, debugLaunch.state == .failed {
                        applyDebugState(debugLaunch)
                    }
                    #endif
                }
            }
            reader = content.reader
            content.reader.clearJournalSearchResults = { searchModel?.reset() }
            content.reader.webUsername = {
                if case .signedIn(let name) = account?.phase { name } else { nil }
            }
            content.reader.publishArticle = { submission in
                if social == nil { social = makeSocial() }
                guard let social else { throw SocialError.signedOut }
                return try await social.publishArticle(submission)
            }
            content.reader.unpublishArticle = { id, audience in
                if social == nil { social = makeSocial() }
                guard let social else { throw SocialError.signedOut }
                try await social.unpublishArticle(id, audience: audience)
            }
            // Publishing as a group (docs/group-articles-design.md). The Reader and Groups meet only here.
            content.reader.articleUsername = { await AccountSetup.username?() }
            if let groupModel, let pages = groupModel.groupPages {
                content.reader.articleGroups = { [weak groupModel] in try await groupModel?.articleGroups() ?? [] }
                content.reader.articleGroupOfDoc = { [weak groupModel] room in await groupModel?.articleGroup(ofDoc: room) }
                content.reader.articleStanding = { id in
                    try await pages.standing(of: id) ?? ArticleStanding(isUp: false, group: nil)
                }
            }
            calendar = content.calendar
            web = content.web
            tasks = content.tasks
            weather = content.weather
            #if DEBUG
            if let debugLaunch, debugLaunch.state != .normal {
                if debugLaunch.state == .sample {
                    reader?.skipsAutomaticLoad = true
                    tasks?.skipsAutomaticLoad = true
                    calendar?.skipsAutomaticLoad = true
                    messages.skipsAutomaticLoad = true
                } else {
                    switch debugLaunch.module {
                    case .reader: reader?.skipsAutomaticLoad = true
                    case .tasks: tasks?.skipsAutomaticLoad = true
                    case .calendar: calendar?.skipsAutomaticLoad = true
                    case .messages: messages.skipsAutomaticLoad = true
                    default: break
                    }
                }
                if debugLaunch.state == .empty {
                    applyDebugState(debugLaunch)
                }
            }
            #endif
            clock = content.clock
            refreshers[.weather] = content.weather.refresher
            contacts = content.contacts
            refreshers[.contacts] = content.contacts.refresher
            connectContacts(content.contacts, registry: content.registry)
            content.hiking.units = HikeUnits.stored(in: accountDefaults)
            hiking = content.hiking
            health = content.health
            // Trips from templates reach the Calendar and Tasks through these, never by import.
            content.hiking.eventMaker = content.calendar
            content.calendar.invitationMailer = MailInvitationMailer(account: mail)
            #if os(iOS)
            HikeActivitySetup.wire(content.hiking)
            SiriMessages.model = messages
            #endif
            content.hiking.taskMaker = content.registry.taskMaker
            content.hiking.isInHealth = { [registry = content.registry] id in await registry.isActivityInHealth(id) }
            content.hiking.onHikesChanged = { [weak model = content.health] in
                guard let model, health === model, contentSession != nil else { return }
                Task { await model.reloadActivities() }
            }
            news = content.news
            content.news.onListen = { [weak newsModel = content.news, weak readerModel = content.reader] article, ref in
                guard let newsModel, news === newsModel, let readerModel, reader === readerModel,
                      let story = NewsModel.listenStory(for: article, reference: ref),
                      let track = ListenTrack(id: ref.id, title: story.attribution, text: story.spokenText, source: ref)
                else { return }
                readerModel.listen.playSingle(track)
            }
            // A hike or workout shared opens Social's composer with it. Nothing posts until Post is pressed.
            content.hiking.onShare = { draft in
                if !shareToSocial(draft) { hiking?.notice = "Sign in to share to Social" }
            }
            content.health.onShare = { draft in
                if !shareToSocial(draft) { health?.notice = "Sign in to share to Social" }
            }
            // A workout sent to chat opens Messages' send sheet. Nothing goes out until Send is pressed.
            content.health.onSendToChat = { [weak model = content.health] request in
                guard let model, health === model else { return }
                stageShare(request, from: .health)
            }
            content.ai.bridge = AppAIToolBridge(
                busySources: content.registry.busySources,
                calendar: content.calendar, mail: mail, tasks: content.tasks, reader: content.reader,
                weather: content.weather, messages: messages, contacts: content.contacts, hiking: content.hiking,
                health: content.health, music: content.music, web: content.web, clock: content.clock, news: content.news,
                photos: { photos }, social: { social }, groups: { groups }
            )
            ai = content.ai
            content.ai.onShowUpcoming = { openHomeShortcut(.upcoming) }
            music = content.music
            content.music.onSendToChat = { [weak model = content.music] request in
                guard let model, music === model else { return }
                stageShare(request, from: .player)
            }
            content.music.onShareToSocial = { [weak model = content.music] draft in
                guard let model, music === model, open == .player else { return }
                if !shareToSocial(draft) { model.notice = "Sign in to share to Social." }
            }
            sharedLists = makeSharedLists(directory: content.registry.profiles)
            groups = groupModel
            #if DEBUG
            // Made after the screenshot's state was applied, when that state isn't the sample.
            if let debugLaunch, debugLaunch.module == .groups { applyDebugState(debugLaunch) }
            #endif
            groupModel?.documentEditor = content.registry.documentEditor
            // Database rules draft posts for a group's text channels; each one is posted only once approved.
            DatabaseAutomationHooks.shared.channels = { [weak groupModel] docRoom in
                guard let groupModel, let group = groupModel.groups.first(where: { $0.docs.contains { $0.room == docRoom } }) else { return [] }
                return groupModel.channels(of: group).filter { $0.kind == .text }.map { ($0.room, $0.name) }
            }
            DatabaseAutomationHooks.shared.post = { [weak messages] text, room in
                guard let messages else { throw MessagesError.notSignedIn }
                try await messages.postApproved(text, to: room)
            }
            groupModel?.docHosts = content.registry.groupDocHosts
            #if DEBUG
            if let debugLaunch, debugLaunch.module == .groups, let page = debugLaunch.scrollPosition,
               ["gfile", "comments", "m-comment", "gmarks", "gread"].contains(page) {
                groupModel?.docHosts[.reader] = ReaderGroupDocHost()
            }
            #endif
            // Ask with sources reads only what the person picks in a group, on this phone.
            groupModel?.sourceAnswering = content.ai
            groupModel?.onAgentActivity = { [weak ai = content.ai] entry in
                Task { await ai?.noteGroupActivity(entry.logLine, sent: entry.leftThePhone, at: entry.date) }
            }
            groupModel?.modelSettings = GroupModelSettingsProvider { [weak model = content.ai] done in
                guard let model else { return AnyView(EmptyView()) }
                return AnyView(AIModelView(model: model, onDone: done))
            }
            // The chat asks while it draws, when this view's own state reads as an old copy, so none is read here.
            // It's cleared with the groups.
            messages.groupCommands = { [weak groupModel, weak taskList = content.tasks] channel in
                guard let groupModel,
                      let group = groupModel.groups.first(where: { groupModel.channels(of: $0).contains { $0.room == channel } }),
                      let role = groupModel.ownRole(in: group), role >= .member else { return [] }
                return ComposerSlashCommand.allCases.filter { command in
                    switch command {
                    case .task: taskList != nil
                    case .event: groupModel.canAddEvent(in: group)
                    case .doc: groupModel.canCreateDocs(in: group)
                    case .ask: groupModel.canAsk(in: group)
                    }
                }
            }
            // Nil once it opened, or why it couldn't.
            messages.openGroupCommand = { [weak groupModel] channel, command, words in
                let refused = "That command isn’t available here."
                guard let groupModel, groups === groupModel,
                      let group = groupModel.groups.first(where: { groupModel.channels(of: $0).contains { $0.room == channel } }),
                      let role = groupModel.ownRole(in: group), role >= .member else { return refused }
                switch command {
                case .task:
                    guard tasks != nil else { return refused }
                    newTaskRequest = NewTaskRequest(title: words)
                    return nil
                case .event:
                    guard groupModel.canAddEvent(in: group) else { return refused }
                    if let problem = await groupModel.startEvent(titled: words, in: group) { return problem }
                    guard groups === groupModel else { return refused }
                case .doc:
                    guard groupModel.canCreateDocs(in: group) else { return refused }
                    groupModel.documentDraft = (group.room, words)
                case .ask:
                    return groupModel.askGroupSources(group: group.room, question: words) ? nil : refused
                }
                open = nil
                homeGroup = group.room
                return nil
            }
            groupModel?.showAskReview = { [weak groupModel] room in
                guard let groupModel, groups === groupModel else { return }
                clearAsk()
                open = nil
                homeGroup = room
            }
            groupModel?.placeForecaster = { [registry = content.registry] in registry.placeForecaster }
            content.hiking.groupHiking = groupModel
            // Busy times for a free/busy reply the person allowed: timed calendar events only, never their details.
            groupModel?.busyTimes = { [registry = content.registry] start, end in
                let sources = registry.busySources
                guard !sources.isEmpty else { return nil }
                var busy: [DateInterval] = []
                for source in sources {
                    // A calendar that can't be read stops the reply, so it never claims someone is free.
                    guard let times = await source.busyTimes(from: start, to: end) else { return nil }
                    busy += times
                }
                return busy
            }
            groupModel?.focusingUntil = { [weak clock = content.clock] in clock?.focusingUntil }
            groupModel?.documents = content.registry.providers(for: .messages).first { $0.module == .reader }
            groupModel?.openReference = { [weak groupModel] ref, room in
                guard let groupModel, groups === groupModel, let registry else { return false }
                if ref.module == .messages { return registry.groupEvents?.openGroupChannel(ref, in: room) == true }
                guard ref.module == .reader, registry.handler(for: ref) != nil else { return false }
                show(ref)
                return true
            }
            NotificationHub.shared.preferencesChanged["groupCalendar"] = { [weak groupModel] in
                Task { await groupModel?.updateReminders() }
            }
            content.reader.shared = makeSharedDocs(directory: content.registry.profiles)
            // Shared docs answer asks for a copy on the refresh beat, at launch, on coming back and in
            // the background, so someone who joined later isn't left waiting for the Reader to be opened.
            // Only while Messages is connected: this never signs in to it.
            AppRefresh.shared.extras["sharedDocs"] = { @MainActor [weak reader = content.reader, messages] in
                guard messages.phase == .ready else { return }
                // It reads every shared doc's whole room, so it keeps to the Reader's own interval.
                await reader?.shared?.refreshIfDue()
            }
            refreshers[.reader] = content.reader.refresher
            refreshers[.tasks] = content.tasks.refresher
            refreshers[.calendar] = content.calendar.refresher
            refreshers[.web] = content.web.refresher
            AppRefresh.shared.extras["social"] = { @MainActor in
                guard scenePhase == .active, !AppRefresh.shared.removed.contains(.social) else { return }
                await social?.refreshForHome()
            }
            refreshers[.messages] = messages.refresher
            #if os(iOS)
            // Instant Gmail sync: a push fetches and notifies, and the watches renew on the refresh beat.
            PushSetup.shared.onWake = { [mail] in
                await mail.current.refreshForPush(details: GmailPushSettings.shared.showsDetails)
            }
            PushSetup.shared.keepWatching = { [mail] in
                if let plan = PushSetup.plan() { await mail.current.keepGmailWatching(plan) }
            }
            AppRefresh.shared.extras["gmailPush"] = { await PushSetup.shared.renew() }
            PushSetup.shared.start()
            NotificationsSetup.connect(messages: messages)
            Outbox.shared.register(messages, for: .messages)
            Outbox.shared.register(content.reader, for: .reader)
            Outbox.shared.startWatchingNetwork()
            // Review opens the module once the Outbox sheet has gone.
            Outbox.shared.onReview = { module in
                recentModule = module
                pendingOpen = module
                showingOutbox = false
            }
            NotificationsSetup.connect(calendar: content.calendar)
            Outbox.shared.register(content.calendar, for: .calendar)
            NotificationsSetup.connect(tasks: content.tasks, clock: content.clock, weather: content.weather, reader: content.reader, ai: content.ai, health: content.health)
            #endif
            // A pull also brings in the person's other devices. The app already syncs with them on
            // opening and on coming back, so the minute-by-minute refresh leaves it out.
            for refresher in [content.reader.refresher, content.calendar.refresher, content.web.refresher, content.tasks.refresher] {
                refresher.add("other devices", limit: .seconds(120), onlyWhenPulled: true) { [account] in
                    guard let sync = account?.sync else { return .done }
                    await sync.syncNow()
                    return sync.isAvailable && sync.status == .failed ? .failed(Refresher.syncLine) : .done
                }
            }
            web?.onSentToReader = { Task { await reader?.load() } }
            Task { await takeSharedLinks() }
            web?.onOpenInReader = { show($0) }
            mailWiring.connect(content.mail)
            photosWiring.connect(content.photos)
            mail.receiver = content.registry.receiver(for: .mail)
            mail.readerAttachments = content.registry.readerAttachments
            messages.readerAttachments = content.registry.readerAttachments
            messages.readerReceiver = content.registry.receiver(for: .messages)
            messages.onOpenInReader = { ref in
                Task { await reader?.load() }
                show(ref)
            }
            messages.openElsewhere = { room, place in openRoom(room, place) }
            groups?.readerAttachments = content.registry.readerAttachments
            groups?.origins = content.reader.places as? any GroupOriginKeeping
            mail.onSentToReader = { Task { await reader?.load() } }
            mail.onOpenInReader = { ref in
                if open == .mail { show(ref) }
            }
            registry = content.registry
            messages.people.directory = content.registry.profiles
            messages.people.followers = makeFollowerDirectory()
            connectTasks(content.registry)
            AppRefresh.shared.registry = content.registry
            syncAreas = content.areas
            #if DEBUG
            if let debugLaunch, debugLaunch.state == .sample {
                applyDebugState(debugLaunch)
            }
            if let debugLaunch, let target = debugLaunch.contentTarget {
                _ = routeDebugContentTarget(target)
            }
            #endif
            refreshRecoveryLabels()
            contentProblem = nil
            if tellOwner { Task { await tellWhoIsHere() } }
        } catch is ContentSetup.SignedOut {
            contentProblem = .signedOut
        } catch KeyStoreError.keyMissing {
            contentProblem = .keyMissing
        } catch {
            contentProblem = .keyUnavailable
        }
    }

    /// The tiles show live content, so it opens with the home page. This has to come after the device
    /// is settled, and it follows the same rules as opening a module.
    private func openContentForHome(loadPhotos: Bool = true, refreshSaved: Bool = false) async {
        if reader == nil { prepareContent(tellOwner: false) }
        #if DEBUG
        if debugLaunch?.state == .sample {
            if let debugLaunch { applyDebugState(debugLaunch) }
            return
        }
        #endif
        guard reader != nil else { return }
        let interval = Self.launchTiming.beginInterval("Home content")
        defer { Self.launchTiming.endInterval("Home content", interval) }
        let needsReader = reader?.phase == .loading || (refreshSaved && (readerSnapshot != nil || reader?.showingSavedCopy == true))
        let needsCalendar = calendar?.phase == .loading || (refreshSaved && calendar?.phase == .ready)
        let needsTasks = tasks?.phase == .loading || (refreshSaved && tasks?.phase == .ready)
        // Every fixed tile loads, even on a phone with an older hidden-module list.
        let needsWeather = weather?.phase == .loading
        let needsClock = clock?.phase == .loading
        let needsContacts = contacts?.phase == .loading
        let needsHiking = hiking?.phase == .loading
        let needsHealth = health?.phase == .loading
        let needsAI = ai?.phase == .idle
        let needsMusic = music?.phase == .idle
        async let ownerReady: Void = tellWhoIsHere(loadPhotos: loadPhotos)
        async let readerLoad: Void = { @MainActor in if needsReader { await reader?.load() } }()
        async let calendarLoad: Void = { @MainActor in if needsCalendar { await calendar?.load() } }()
        async let tasksLoad: Void = { @MainActor in if needsTasks { await tasks?.load() } }()
        async let weatherLoad: Void = { @MainActor in if needsWeather { await weather?.load() } }()
        async let clockLoad: Void = { @MainActor in if needsClock { await clock?.load() } }()
        async let contactsLoad: Void = { @MainActor in if needsContacts { await contacts?.load() } }()
        async let hikingLoad: Void = { @MainActor in if needsHiking { await hiking?.load() } }()
        async let aiLoad: Void = { @MainActor in if needsAI { await ai?.load() } }()
        async let musicLoad: Void = { @MainActor in if needsMusic { await music?.load() } }()
        async let newsLoad: Void = { @MainActor in if !refreshSaved { await news?.load() } }()
        async let healthLoad: Void = { @MainActor in if needsHealth { await health?.load() } }()
        _ = await (ownerReady, readerLoad, calendarLoad, tasksLoad, weatherLoad, clockLoad, contactsLoad, hikingLoad, aiLoad, musicLoad, newsLoad, healthLoad)
        await warmMailForHome(waitForCheck: false)
    }

    /// So the Mail tile has something to show before Mail is opened. A new mailbox model (another account,
    /// a new key) needs this too, so it isn't only done when content first opens.
    /// iOS would otherwise suspend the app mid-write to the message store and kill it (0xdead10cc).
    /// The background task gives the sync time to stop cleanly.
    private func pauseMessagesBeforeSuspend() {
        let application = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = application.beginBackgroundTask(withName: "Pause message sync") {
            application.endBackgroundTask(task)
            task = .invalid
        }
        Task {
            // A file on its way into a group gets there first. iOS gives about 30 seconds in all.
            await groups?.leave(within: .seconds(15))
            guard application.applicationState == .background else {
                if task != .invalid { application.endBackgroundTask(task) }
                return
            }
            // Something else in the background still needs them, and pauses them when it's done.
            if !AppRefresh.shared.isWorkingInBackground { await messages.pauseSync() }
            // Back already, so the return to the app found the sync still running and left it alone.
            if application.applicationState == .active { await messages.wakeSync() }
            if task != .invalid { application.endBackgroundTask(task) }
        }
    }

    private func warmMailForHome(waitForCheck: Bool = true) async {
        #if DEBUG
        if let debugLaunch, debugLaunch.state == .sample {
            applyMailFixture(debugLaunch)
            return
        }
        #endif
        guard reader != nil else { return }
        let mail = mail.current
        await mail.showStored()
        // The check behind it isn't waited for past what's saved, unless nothing is.
        if mail.phase == .ready || !waitForCheck { Task { await mail.warmForHome() } } else { await mail.warmForHome() }
    }

    /// Each module that keeps itself up to date fetches what's new, quietly.
    /// Pass `force: true` on explicit pull-to-refresh or Retry to bypass automatic intervals.
    private func refreshAhead(force: Bool = false) async {
        #if DEBUG
        if debugLaunch?.state == .sample { return }
        #endif
        sharedAccess.beat = UUID()
        await AppRefresh.shared.refresh(force: force)
        await refreshVisibleHomeFeeds()
        let moduleFailed = reader?.libraryRefreshFailed == true
            || tasks?.refreshFailed == true
            || calendar?.refreshFailed == true
            || messages.refreshFailed
        #if DEBUG
        let debugHomeFailed = debugLaunch?.screen == "home" && debugLaunch?.state == .failed
        homeRefreshFailed = !effectiveIsOffline && (moduleFailed || debugHomeFailed)
        #else
        homeRefreshFailed = !effectiveIsOffline && moduleFailed
        #endif
    }

    private func refreshVisibleHomeFeeds() async {
        guard scenePhase == .active, open == nil, !launching, !showingAccount, !askingForKey, !showingSearch,
              !quickAddingTask, newTaskRequest == nil, linkedProfile == nil, profileEditor == nil, askTarget == nil,
              contentSession != nil else { return }
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else { return }
        #endif
        async let topStories: Void = {
            @MainActor in
            await news?.refreshHomeTopStories()
        }()
        async let socialFeed: Void = {
            @MainActor in
            await social?.refreshForHome()
        }()
        _ = await (topStories, socialFeed)
    }

    /// Web keeps things only for the key's owner, and Mail shows only the owner's mailbox.
    private func tellWhoIsHere(loadPhotos: Bool = true) async {
        photosTurn += 1
        let turn = photosTurn
        let owner = await account?.backup?.deviceOwner()
        // Drive files open in memory only, and go whenever who's here changes, signing out included.
        let isSignedIn = if case .signedIn = account?.phase { true } else { false }
        await reader?.drive?.use(owner: isSignedIn ? owner : nil)
        guard turn == photosTurn else { return }
        await mailWiring.use(account: owner)
        guard turn == photosTurn else { return }
        let vault = mailWiring.vault
        mail.use(account: owner, restart: vault !== installedMailVault)
        mail.people = isSignedIn && owner != nil ? registry?.people : nil
        installedMailVault = vault
        #if os(iOS)
        if let owner, vault?.account == owner {
            NotificationsSetup.connect(mail: mail)
        } else {
            NotificationHub.shared.unregister(.mail)
        }
        #endif
        // Photos go to the server as they're added, so only a device that can sync gets a library.
        let canSync = await account?.backup?.deviceCanSync() ?? false
        if turn == photosTurn, await photosWiring.use(account: canSync ? owner : nil), turn == photosTurn {
            let model = PhotosModel(library: photosWiring.library, unavailable: photosReason())
            model.sender = photosSender()
            model.taskMaker = registry?.taskMaker
            model.googleAccounts = ContentSetup.googleAccounts()
            photos = model
            if loadPhotos { await model.load() }
        } else if turn == photosTurn, photos.account != photosWiring.library?.account
                    || (photosWiring.library == nil && photos.phase != .unavailable(title: photosReason().title, detail: photosReason().detail)) {
            // The model on screen must always be the current library's, or none.
            let model = PhotosModel(library: photosWiring.library, unavailable: photosReason())
            model.sender = photosSender()
            model.taskMaker = registry?.taskMaker
            model.googleAccounts = ContentSetup.googleAccounts()
            photos = model
            if loadPhotos { await model.load() }
        }
        await web?.use(account: owner)
    }

    /// Shared lists travel in Matrix rooms, which run only where the Matrix SDK is linked.
    /// So the Social tile shows the newest posts without opening Social first. Not while it's off Home.
    /// Opens Social's composer with a post another module started (issue 240). The person checks it, picks
    /// who sees it and presses Post; nothing is sent before that.
    @discardableResult
    private func shareToSocial(_ draft: PostDraft) -> Bool {
        guard contentSession != nil else { return false }
        if social == nil { social = makeSocial() }
        guard let social else { return false }
        social.draft = draft
        social.homeRequest = .compose
        bringUp(.social)
        return true
    }

    private func openSocialForHome() async {
        guard case .signedIn = account?.phase else { return }
        // Made even when its tile is off Home, so likes, follows and comments still notify. It loads
        // its feed only for the tile, or when opened.
        if social == nil { social = makeSocial() }
        await social?.load()
    }

    /// Who follows the signed-in person, for Messages' broadcast channels, which invite only followers.
    /// Messages never imports Social: it only sees Core's `FollowerDirectory`.
    private func makeFollowerDirectory() -> (any FollowerDirectory)? {
        guard let config = AccountSetup.config, let token = AccountSetup.searchToken, let username = AccountSetup.username else { return nil }
        let server = RestSocialServer(base: config.url, publishableKey: config.publishableKey, token: token, username: username)
        return SocialFollowerDirectory(server: server, username: username)
    }

    private func makeArticleServer() -> RestSocialServer? {
        guard let config = AccountSetup.config, let token = AccountSetup.searchToken, let username = AccountSetup.username else { return nil }
        return RestSocialServer(base: config.url, publishableKey: config.publishableKey, token: token, username: username)
    }

    /// Social for whoever is signed in. Friends and Close-friends posts ride Messages' Matrix connection,
    /// in their own encrypted rooms, which only the iPhone build has.
    private func makeSocial() -> SocialModel? {
        #if DEBUG
        // With `-as`, Social is given an address that goes nowhere and no Messages, so nothing reaches the
        // network or the account. Seeded before any Home refresh can start, and again if it's recreated.
        if let debugLaunch, debugLaunch.state != .normal {
            let page = debugLaunch.module == .mail ? "mail" : debugLaunch.scrollPosition
            let state = debugLaunch.module == .social || debugLaunch.isSpecialScreen
                ? requestedDebugLaunch?.state ?? debugLaunch.state : debugLaunch.state
            let still = SocialModel.isolatedSample(state.rawValue, page: page)
            return still
        }
        #endif
        guard let server = makeArticleServer() else { return nil }
        #if canImport(MatrixRustSDK)
        let rooms: (any SharedRooms)? = MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.social)
        #else
        let rooms: (any SharedRooms)? = nil
        #endif
        let keys = contentKeys
        let model = SocialModel(server: server, privateRooms: rooms, profiles: AccountSetup.profiles, remembered: .standard, blueskyActivity: { username in
            guard await AccountSetup.username?() == username,
                  let account = await AccountSetup.accountID?(), let owner = UUID(uuidString: account),
                  !keys.isMoving, try await keys.keyOwner() == account else {
                throw SocialError.refused("Your content key isn't available on this device.")
            }
            let key = try await keys.rootKey()
            guard await AccountSetup.accountID?() == account, await AccountSetup.username?() == username,
                  !keys.isMoving else { throw SocialError.signedOut }
            return BlueskyActivity(owner: owner, rootKey: key)
        })
        model.taskMaker = registry?.taskMaker
        model.readerAttachments = registry?.readerAttachments
        model.receiver = registry?.receiver(for: .social)
        model.sharedRoomLookup = { [weak model] room in
            guard let model else { return false }
            return model.hasSharedRoom(room)
        }
        model.isRequestCurrent = { request in
            AlertRouter.shared.current?.id == request
        }
        model.onManualNavigation = {
            AlertRouter.shared.cancel()
        }
        model.onOpenInReader = { [weak model] ref in
            guard let model, social === model, open == .social else { return }
            show(ref)
        }
        model.contactMaker = registry?.contactMaker
        model.onUpdateArticle = { [weak model] post in
            guard let model, social === model, let reader else { return }
            if let ref = reader.editArticle(publication: post.id) { show(ref) }
            else { model.notice = "The draft of this article isn’t on this iPhone." }
        }
        model.backgroundStore = account?.backgroundStore
        model.onListenToArticle = { [weak model] post in
            guard let model, social === model, contentSession != nil, let reader,
                  let track = ListenTrack(id: post.id, title: post.headline, text: post.body, source: SocialModel.ref(for: post))
            else { return }
            reader.listen.play(track)
        }
        model.onStoryReaction = { [weak model] name in
            startLinkedChat(name, storyHeart: true) { [weak model] message in
                guard let model, social === model else { return }
                model.notice = message
            }
        }
        model.onWriteArticle = {
            Task {
                guard let reader, await reader.openNewArticle() else { return }
                bringUp(.reader)
            }
        }
        model.onMessage = { [weak model] name in
            startLinkedChat(name) { [weak model] message in
                guard let model, social === model else { return }
                model.notice = message
            }
        }
        model.onShare = { [weak model] request in
            guard let model, social === model else { return }
            stageShare(request, from: .social)
        }
        model.blockList = messages.blockList
        model.sharedGroupName = { name in
            groups?.groups.first { group in group.members.contains { $0.username.lowercased() == name.lowercased() } }?.name
        }
        model.accountID = SignedInAccount.shared.id
        model.snapshotStore = snapshotStore
        (messages.blockList as? AppBlockList)?.social = model
        Outbox.shared.register(model, for: .social)
        model.onEditProfile = { profileEditor = .edit }
        model.onShareProfile = { profileEditor = .share }
        #if os(iOS)
        NotificationsSetup.connect(social: model)
        #endif
        return model
    }

    /// Closes every module's content, for a key change or an account leaving. Nothing is deleted.
    private func closeContent(clearDeliveredAlerts: Bool = false, keepPendingForOwner: String? = nil) async {
        closingContent = true
        defer { closingContent = false }
        clearContentPresentations()
        social?.forgetBlueskyAccount()
        social?.closeSaved()
        Outbox.shared.unregister(.social)
        social = nil
        launchSetupTask?.cancel()
        launchSetupTask = nil
        syncReadyTask?.cancel()
        syncReadyTask = nil
        homeSnapshotCoordinator?.reset()
        homeSnapshotCoordinator = nil
        homeSnapshotRead?.cancel()
        homeSnapshotRead = nil
        snapshotRead?.cancel()
        snapshotRead = nil
        snapshotStore = nil
        homeSnapshot = nil
        readerSnapshot = nil
        messagesSnapshot = nil
        tasksSnapshot = nil
        calendarSnapshot = nil
        #if os(iOS)
        NotificationsSetup.disconnect(clearDeliveredAlerts: clearDeliveredAlerts, keepPendingForOwner: keepPendingForOwner)
        #endif
        messages.requestedChat = nil
        mail.people = nil
        mail.readerAttachments = nil
        messages.readerAttachments = nil
        messages.readerReceiver = nil
        messages.onOpenInReader = nil
        messages.openElsewhere = nil
        // Photos first, before any wait, so the home tile can't show the old key's photos meanwhile.
        photosTurn += 1
        photos = PhotosModel(library: nil)
        messages.openGroupCommand = nil
        messages.groupCommands = nil
        let previousGroups = groups
        groups = nil
        homeGroup = nil
        await previousGroups?.closeCalendar()
        await account?.sync?.pause()
        await reader?.stopForKeyChange()
        await calendar?.stopForKeyChange()
        await web?.stopForKeyChange()
        await tasks?.stopForKeyChange()
        await weather?.stopForKeyChange()
        weather = nil
        // A key change keeps the account, so its alarms keep ringing.
        if clearDeliveredAlerts { await stopClock() }
        clock = nil
        await contacts?.stopForKeyChange()
        contacts = nil
        messages.people.lookup = nil
        await news?.close()
        news = nil
        await hiking?.stopForKeyChange()
        hiking = nil
        await health?.stopForKeyChange()
        health = nil
        await ai?.close()
        ai = nil
        await music?.close()
        music = nil
        reader = nil
        AppRefresh.shared.extras["social"] = nil
        AppRefresh.shared.extras["sharedDocs"] = nil
        calendar = nil
        web = nil
        tasks = nil
        sharedLists = nil
        await mailWiring.disconnect()
        installedMailVault = nil
        mail.keyChanged()
        photosTurn += 1
        await photosWiring.disconnect()
        photos = PhotosModel(library: nil)
        registry = nil
        messages.people.directory = nil
        messages.people.followers = nil
        messages.taskMaker = nil
        AppRefresh.shared.registry = nil
        syncAreas = []
        contentProblem = nil
        GroupDocAttachmentCrypto.cleanupDecryptedLaunchDirectory()
        if clearDeliveredAlerts { PlainLeftovers.sweep() }
    }

    /// Stops the leaving account's alarms, timers, bedtime and focus, even if its Clock never opened here.
    /// A session that lapsed, or that couldn't be read just now, isn't someone leaving: a wake-up alarm
    /// still rings, and whoever signs in next sets their own (`followAccount`).
    private func stopClock() async {
        // Signing out clears `hasSignedInHere` first, and another account taking over has an ID.
        if account?.hasSignedInHere == true, await AccountSetup.accountID?() == nil {
            lapsedAccount = lapsedAccount ?? followedAccount
            return
        }
        if let clock { await clock.stopForAccountChange() } else { await SystemAlarms.make().cancelEverything() }
    }

    /// Opens the signed-in account's own space, after anyone else's has closed. Each account on this
    /// device sees only its own notes, calendar, tasks and Home; signed out, the modules ask to sign in.
    private func followAccount(loadPhotos: Bool = true, loadContent: Bool = true, deferNonHomeWork: Bool = false) async {
        let now = await AccountSetup.accountID?()
        guard now != followedAccount || (now != nil && SignedInAccount.shared.id == nil) else { return }
        if reader != nil || registry != nil || groups != nil {
            await closeContent(
                clearDeliveredAlerts: now != followedAccount,
                keepPendingForOwner: now == followedAccount ? now : nil
            )
            account?.sync?.resume()
        } else {
            #if os(iOS)
            if followedAccount != nil, now != followedAccount { NotificationsSetup.disconnect() }
            #endif
        }
        if let previous = followedAccount, previous != now, let id = UUID(uuidString: previous) {
            clearGroupSearch(for: previous)
            // Recent goes with the account, like group search.
            SearchRecents.shared.erase(owner: previous)
            SavedSnapshotStore.erase(account: previous)
            DatabaseAutomations.shared.erase(owner: previous)
            GroupsModel.discardNames(for: id)
        }
        if let now, let lapsed = lapsedAccount {
            if lapsed != now { await SystemAlarms.make().cancelEverything() }
            lapsedAccount = nil
        }
        ContentSetup.follow(account: now)
        followedAccount = now
        if now != nil, case .signedIn(let username) = account?.phase {
            followedUsername = username
        } else {
            followedUsername = nil
        }
        accountDefaults = ContentSetup.defaults()
        messages.placementDefaults = accountDefaults
        guard now != nil else {
            SearchRecents.shared.close()
            DatabaseAutomations.shared.close()
            wireAccountHooks()
            return
        }
        if deferNonHomeWork {
            // Confirm account ownership and return immediately so Home renders from the early
            // snapshot before module models are constructed (Closing 41, 47).
            #if DEBUG
            if let debugLaunch, debugLaunch.state == .sample {
                if reader == nil { prepareContent(tellOwner: false) }
                applyDebugState(debugLaunch)
            }
            #endif
            return
        }
        SearchRecents.shared.open(owner: now!)
        DatabaseAutomations.shared.open(owner: now!)
        if let book = DatabaseAutomations.shared.rulesBook {
            Task { await DatabaseAutomations.shared.attachRulesBook(book) }
        }
        wireAccountHooks()
        account?.startedNewAccount()
        #if os(iOS)
        if let owner = SignedInAccount.shared.id {
            NotificationHub.shared.activate(owner: owner)
            NotificationsSetup.connectMessages(messages)
        }
        #endif
        await account?.backup?.settleDevice()
        if reader == nil { prepareContent(tellOwner: false) }
        #if DEBUG
        if debugLaunch?.state == .sample {
            if let debugLaunch { applyDebugState(debugLaunch) }
            return
        }
        #endif
        if loadContent { await openContentForHome(loadPhotos: loadPhotos) }
    }

    private func clearGroupSearch(for previous: String) {
        #if canImport(MatrixRustSDK)
        if let service = messages.connectedService as? MatrixMessagesService, service.account == previous {
            service.searchStore.signOut()
        }
        #endif
        groups?.clearSearch(account: previous)
        if let paths = MessagesStorePaths.existing(account: previous) {
            try? FileManager.default.removeItem(at: paths.data.appendingPathComponent("group-search"))
        }
        messages.searchTarget = nil
    }

    /// Signing out, or in as someone else, leaves nothing of the last account's behind: Social and shared
    /// lists are made again for whoever is next, and Messages stops the last account's connection. The
    /// content key and Messages' stores stay on the device, as the standing rules say.
    private func watchAccountChanges() {
        account?.revokeMatrixDevice = { username, device in
            #if canImport(MatrixRustSDK)
            guard let id = await AccountSetup.accountID?(), id == SignedInAccount.shared.id,
                  let pass = AccountSetup.matrixPass, account?.phase == .signedIn(username: username) else { return false }
            do {
                try await MatrixMessagesService.revokeOtherSessions(
                    account: id, connected: messages.connectedService as? MatrixMessagesService,
                    only: device, pass: pass
                )
                return true
            } catch { return false }
            #else
            return false
            #endif
        }
        account?.revokeOtherMatrixSessions = { username in
            #if canImport(MatrixRustSDK)
            guard let id = await AccountSetup.accountID?(), id == SignedInAccount.shared.id,
                  let pass = AccountSetup.matrixPass, account?.phase == .signedIn(username: username) else { return false }
            do {
                try await MatrixMessagesService.revokeOtherSessions(
                    account: id, connected: messages.connectedService as? MatrixMessagesService, pass: pass
                )
                return true
            } catch { return false }
            #else
            return false
            #endif
        }
        account?.twoFactor?.managedPublicGroup = {
            groups?.groups.first { $0.isPublic && $0.role(of: groups?.ownUsername)?.manages == true }?.name
        }
        account?.signOutFailed = {
            mail.signOutFailed()
            #if os(iOS)
            PushSetup.shared.resume()
            #endif
        }
        account?.willSignOut = {
            mail.beginSignOut()
            #if os(iOS)
            await PushSetup.shared.unregister()
            #endif
        }
        account?.onAccountLeft = { _ in
            mail.use(account: nil, restart: true)
            GroupDocAttachmentCrypto.cleanupDecryptedLaunchDirectory()
            PlainLeftovers.sweep()
            ProgressJobs.shared.clear()
            if let previous = followedAccount { clearGroupSearch(for: previous) }
            if case .signedOut = account?.phase, let previous = followedAccount, let id = UUID(uuidString: previous) {
                groups?.signedOut(account: id)
                social?.signedOut()
                GroupInviteKeychainStore(store: KeychainKeyStore(service: "app.totality.group-invites")).clearAll(account: id)
                GroupsModel.discardMutes(for: id, defaults: ContentSetup.defaults())
                messages.discardGroupMutes(for: previous)
                ContentSetup.removeKeptSongs(for: previous)
                ReaderWritingPages.signedOut()
            }
            let departingOwner = NotificationHub.shared.owner ?? followedAccount
            #if os(iOS)
            NotificationsSetup.disconnect()
            #endif
            launchGPXURL = nil
            launchPostURL = nil
            heldInvite = HeldLink()
            launchDocURL = nil
            launchWidgetLink = nil
            mail.people = nil
            messages.requestedChat = nil
            clearContentPresentations()
            social?.closeSaved()
            Outbox.shared.unregister(.social)
            social = nil
            if sharedLists != nil, let registry { sharedLists = makeSharedLists(directory: registry.profiles) }
            messages.openGroupCommand = nil
            messages.groupCommands = nil
        let previousGroups = groups
            groups = nil
            homeGroup = nil
            if reader?.shared != nil, let registry { reader?.shared = makeSharedDocs(directory: registry.profiles) }
            if open == .social { open = nil }
            Task {
                await stopClock()
                await previousGroups?.closeCalendar()
                #if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
                await voiceCalls.watch(nil, chats: [], leaving: true)
                #endif
                await messages.checkAccount()
                // The last account's reminders stop ringing here. They come back when it signs in again.
                await SystemTaskReminders.shared.replace(with: [], places: [])
                await SystemReminders.clearPending(groups: false, departingOwner: departingOwner)
                await SystemReminders.clearPending(groups: true, departingOwner: departingOwner)
                await SystemReminders.clearSnoozed(departingOwner: departingOwner)
                await SystemAIReminders.clearPending(departingOwner: departingOwner)
                await followAccount()
                await tellWhoIsHere()
            }
        }
        // Always the Social of whoever is signed in now, never a model made for someone before them.
        account?.onOpenSocialProfile = {
            showingAccount = false
            if social == nil { social = makeSocial() }
            Task { social?.requestedProfile = await AccountSetup.username?() }
            bringUp(.social)
        }
    }

    /// Groups live in their own encrypted rooms over Messages' connection. A channel opens in Messages' chat
    /// screen under its own name, with the group's settings kept out of it.
    private func makeGroups() -> GroupsModel? {
        #if canImport(MatrixRustSDK)
        let groupRooms = MatrixGroupRooms(messages: messages)
        let inviteService: (any GroupInviteService)? = AccountSetup.config.flatMap { config in
            guard let supabaseToken = AccountSetup.searchToken else { return nil }
            return EdgeGroupInviteService(
                config: config,
                supabaseToken: supabaseToken,
                matrixToken: { await groupRooms.inviteAccessToken }
            )
        }
        let inviteSigner: (any GroupInviteSigner)? = inviteService == nil ? nil : AppGroupInviteSigner()
        let inviteKeyStore = KeychainKeyStore(service: "app.totality.group-invites")
        let model = GroupsModel(
            rooms: groupRooms,
            defaults: ContentSetup.defaults(),
            scheduler: SystemReminders(owner: SignedInAccount.shared.id, groups: true),
            accountID: SignedInAccount.shared.id.flatMap { UUID(uuidString: $0) },
            muting: messages,
            inviteService: inviteService,
            inviteSigner: inviteSigner,
            inviteKeyStore: inviteKeyStore
        )
        model.snapshotStore = snapshotStore
        Outbox.shared.register(model, for: .groups)
        model.settlesRoles = true
        model.movesGroups = true
        #if os(iOS)
        SiriGroups.model = model
        AlertRouter.shared.register(model)
        model.isRequestCurrent = { request in
            AlertRouter.shared.current?.id == request
        }
        #endif
        if let config = AccountSetup.config, let token = AccountSetup.searchToken {
            model.groupPages = RestGroupPages(base: config.url, publishableKey: config.publishableKey, token: token)
            model.settlesPages = true
            PublicGroupsRouter.shared.directory = model.groupPages as? any PublicGroupDirectory
        }
        model.shownFirstName = { [messages] username in
            let name = messages.people.shownName(of: username)
            guard !name.isEmpty, name.lowercased() != username.lowercased() else { return nil }
            return name.split(separator: " ").first.map(String.init)
        }
        model.groupMoved = { old, new in
            if homeGroup == old { homeGroup = new }
        }
        messages.onSharedRoomPost = { [weak model] room in
            model?.posted(in: room)
            sharedLists?.posted(in: room)
            reader?.shared?.posted(in: room)
        }
        let account = SignedInAccount.shared.id
        model.searchStorage = { [messages] in
            guard let service = messages.connectedService as? MatrixMessagesService,
                  service.account == account else { return nil }
            return service.searchStore
        }
        model.openSearchMessage = { [messages] room, name, event, thread in
            messages.managedChats[room] = name
            messages.searchTarget = (room, event, thread)
            messages.requestedChat = room
            bringUp(.messages)
        }
        model.quoteInChannel = { [messages] room, name, text in
            guard messages.stageChannelDraft(text, in: room, title: name) else { return false }
            bringUp(.messages)
            return true
        }
        model.readerAttachments = registry?.readerAttachments
        model.channelPreview = { [messages] room in
            messages.chats.first { $0.id == room }.flatMap(messages.homeLastLine)
        }
        model.openChannel = { [messages, weak model] room, name in
            messages.earlierRooms[room] = model?.earlierRoom(behind: room)
            messages.managedChats[room] = name
            messages.managedDetails[room] = model?.groups.first { $0.channels.contains { $0.room == room } }?.name
            messages.requestedChat = room
            bringUp(.messages)
        }
        model.channelMessageOpener = { [messages] msgTarget, reqID, name in
            messages.managedChats[msgTarget.item] = name
            let result = await messages.open(msgTarget, request: reqID)
            let roomKnown = messages.chats.contains(where: { $0.id == msgTarget.item })
                || messages.managedChats[msgTarget.item] != nil
            if result == .opened || (result == .notHere && roomKnown) {
                if let event = msgTarget.event, !event.isEmpty {
                    messages.searchTarget = (room: msgTarget.item, event: event, thread: msgTarget.thread)
                }
                messages.requestedChat = msgTarget.item
                bringUp(.messages, fromAlert: true)
            }
            return result
        }
        messages.backToGroup = { [weak model] channel in
            guard let model else { return }
            open = nil
            // An earlier chat goes back to the group that followed it.
            let current = model.latestRoom(channel)
            homeGroup = model.groups.first { $0.channels.contains { $0.room == current } }?.room ?? homeGroup
        }
        return model
        #else
        return nil
        #endif
    }

    private func makeSharedLists(directory: (any ProfileDirectory)?) -> SharedListsModel? {
        #if canImport(MatrixRustSDK)
        let model = SharedListsModel(rooms: MatrixTaskRooms(messages: messages))
        model.directory = directory
        tasks?.observeSharedLists(model)
        return model
        #else
        return nil
        #endif
    }

    /// The Reader's shared docs (issue 228), in their own encrypted rooms over Messages' connection.
    private func makeSharedDocs(directory: (any ProfileDirectory)?) -> SharedDocsModel? {
        #if canImport(MatrixRustSDK)
        let model = SharedDocsModel(rooms: MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.reader))
        model.directory = directory
        return model
        #else
        return nil
        #endif
    }

    /// Photos shares through Messages, which runs only where the Matrix SDK is linked.
    private func photosSender() -> (any PersonSender)? {
        #if canImport(MatrixRustSDK)
        return MessagesSender(messages: messages)
        #else
        return nil
        #endif
    }

    /// Why Photos can't open on this device, in the words its screen shows.
    private func photosReason() -> (title: String, detail: String) {
        guard let account, case .signedIn = account.phase else { return PhotosModel.signedOut }
        if account.backup?.phase == .otherAccount { return PhotosModel.otherAccountsKey }
        return PhotosModel.needsRecoveryKey
    }

    /// Only a sync that really finished counts, so the screens can't claim safety too early.
    private func refreshRecoveryLabels() {
        let isProtected = account?.sync?.isProtected ?? false
        reader?.isSynced = isProtected
        calendar?.isSynced = isProtected
    }

    /// Sync runs on the same vaults the modules use, so it opens them if nothing has yet.
    private func connectSync() {
        guard let account, let sync = account.sync, let remote = account.syncRemote, let backup = account.backup else { return }
        sync.run = { allowLargeRemoval in
            guard await backup.deviceCanSync() else { return nil }
            prepareContent()
            guard !syncAreas.isEmpty else { return nil }
            // Mail's vault joins only when it's the syncing account's, which `deviceCanSync` just proved
            // is the owner's. One opened for someone else would be left out.
            var areas = syncAreas
            let owner = await backup.deviceOwner()
            if let vault = mailWiring.vault, vault.account == owner { areas.append(vault) }
            let bound = try await remote.forCurrentAccount()
            let engine = SyncEngine(areas: areas, remote: bound, state: FileSyncState(file: try ContentSetup.syncStateFile()))
            await DatabaseAutomations.shared.reloadFromSync()
            let report = try await engine.sync(allowLargeRemoval: allowLargeRemoval) { [weak sync] share in
                await sync?.made(progress: share)
            }
            // Older files move from Supabase Storage to the sealed store a few at a time (issue 54). It
            // stops safely wherever it fails, so it never fails the sync.
            if let movable = bound as? any MovesBodies { _ = try? await movable.moveBodies() }
            return report
        }
        sync.onFinished = {
            refreshRecoveryLabels()
        }
        sync.onChanged = {
            await reader?.load()
            await calendar?.load()
            await web?.load()
            await tasks?.load()
            await weather?.reload()
            await clock?.reload()
            await contacts?.load()
            await hiking?.load()
            await news?.load()
            await DatabaseAutomations.shared.reloadFromSync()
            try? await health?.reloadStored()
            await music?.reload()
            await ai?.load()
            // Marks from another device, so Mail is already up to date when it's opened.
            await mail.current.showStored()
            if mail.current.phase == .ready { await mail.current.refresh() }
        }
        backup.onJoined = {
            await sync.syncNow()
            await tellWhoIsHere()
        }
        backup.onOwnerChanged = { await tellWhoIsHere() }
    }

    private var contentLinkAction: OpenURLAction {
        OpenURLAction { url in routeContentLink(url) }
    }

    private var socialLinkAction: OpenURLAction {
        OpenURLAction { url in openPublicPostLink(url) ? .handled : routeContentLink(url) }
    }

    private func openPublicPostLink(_ url: URL) -> Bool {
        guard let id = SharePolicy.publicPostID(in: url), contentSession != nil,
              let model = social ?? makeSocial() else { return false }
        social = model
        model.requestedPublicPost = id
        bringUp(.social)
        return true
    }

    private func newsListenBar() -> AnyView? {
        guard let listen = reader?.listen, listen.isActive,
              let track = listen.current, track.source?.module == .news else { return nil }
        return AnyView(
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Playing: \(track.title)")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .lineLimit(1)
                ListenBar(listen: listen)
            }
        )
    }

    /// Web over what's open now, which leaving the page goes back to.
    private func bringUpWeb(visit: WebModel.Visit? = nil) {
        let from = open
        bringUp(.web)
        if from != .web {
            webReturn = WebReturn(module: from, chat: from == .messages ? messages.openedChat : nil, visit: visit)
        }
    }

    private func closeWeb() {
        let back = webReturn
        if let chat = back?.chat { messages.requestedChat = chat }
        if let visit = back?.visit { web?.end(visit) }
        open = back?.module
    }

    private enum ContentLinkOutcome {
        case handled
        case safari(URL)
        case system
        case discarded
    }

    private func resolveContentLink(_ url: URL) -> ContentLinkOutcome {
        // A Totality link tapped inside Totality opens here. As a web page it could only say to open the app.
        if opensInTotality(url) {
            openURL(url)
            return .handled
        }
        switch ContentLink.resolvedDestination(for: url, preference: LinkPreferences.shared.destination) {
        case .web:
            if SharePolicy.publicPostID(in: url) != nil {
                return openPublicPostLink(url) ? .handled : .system
            }
            prepareContent()
            web?.open(url)
            bringUpWeb()
            return .handled
        case .system:
            if SharePolicy.publicPostID(in: url) != nil, openPublicPostLink(url) {
                return .handled
            }
            if ContentLink.destination(for: url) == .web {
                return .safari(url)
            }
            return .system
        case nil:
            return .discarded
        }
    }

    private func routeContentLink(_ url: URL) -> OpenURLAction.Result {
        // A tapped mention in any module's text opens where it lives.
        if let mention = Mention(url: url) {
            guard contentSession != nil else { return .discarded }
            openMention(mention)
            return .handled
        }
        switch resolveContentLink(url) {
        case .handled:
            return .handled
        case .safari(let safariURL):
            return SafariLauncher.open(safariURL) ? .handled : .discarded
        case .system:
            return .systemAction
        case .discarded:
            return .discarded
        }
    }

    /// Links the app opens itself: a group's invitation or doc, and someone's profile.
    private func opensInTotality(_ url: URL) -> Bool {
        guard contentSession != nil else { return false }
        if url.host == InviteLink.host { return InviteLink.parse(url) != nil }
        return url.scheme == "totality" && url.host == GroupDocLink.host
    }

    /// An alert or link named a room that isn't a chat, so the app goes to where it is.
    private func openRoom(_ room: String, _ place: RoomPlace, eventID: String? = nil) {
        guard let session = contentSession else { return }
        if groups == nil { groups = makeGroups() }
        guard let groups else { return }
        open = nil
        let request = UUID(), group = homeGroup
        roomRequest = request
        let isCurrent = { session == contentSession && open == nil && roomRequest == request && homeGroup == group }
        if let eventID, !eventID.isEmpty {
            messages.searchTarget = (room: room, event: eventID, thread: nil)
        }
        switch place {
        case .module(let module):
            prepareContent()
            bringUp(module, fromAlert: true)
        case .groupInvite, .group, .groupChannel:
            Task {
                let started = ContinuousClock.now
                var lastLoad = ContinuousClock.now
                Task { await groups.load(); lookedUp = request }
                while !Task.isCancelled {
                    guard isCurrent() else { return }
                    if coverIsUp, ContinuousClock.now < started + .seconds(2) {
                        try? await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    if showRoom(room, in: groups, eventID: eventID) {
                        return
                    }
                    if ContinuousClock.now - lastLoad >= .seconds(3) {
                        lastLoad = ContinuousClock.now
                        await groups.load()
                        lookedUp = request
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        case .chat, .request, .missing:
            break
        }
    }

    /// Goes to a group, one of its docs or channels, or its invitation. False while it isn't listed.
    /// Carries `eventID` through to channel selection so the exact message opens.
    private func showRoom(_ asked: String, in groups: GroupsModel, eventID: String? = nil) -> Bool {
        // A link from before a handover opens what followed.
        let room = groups.latestRoom(asked)
        if let invite = groups.invites.first(where: { $0.room == room }) {
            _ = invite
            homeGroup = nil
            groups.answeringInvites = true
            return true
        }
        if let group = groups.groups.first(where: { $0.room == room || $0.docs.contains { $0.room == room } }) {
            homeGroup = group.room
            // The doc itself, when it's one the group lists for this person.
            if let link = GroupDocLink(group: group.room, doc: room) { Task { _ = await groups.openDocLink(link.url) } }
            return true
        }
        for group in groups.groups {
            guard let channel = groups.channels(of: group).first(where: { $0.room == room }) else { continue }
            homeGroup = group.room
            if channel.kind == .text {
                if let eventID, !eventID.isEmpty {
                    messages.searchTarget = (room: room, event: eventID, thread: nil)
                }
                groups.openChannel?(room, "#\(channel.name)")
            }
            return true
        }
        return false
    }

    private func openMailLink(_ url: URL) {
        // Mail's isolated WKWebView and its text view both use this callback on a tap.
        switch resolveContentLink(url) {
        case .handled, .discarded:
            break
        case .safari(let safariURL):
            SafariLauncher.open(safariURL)
        case .system:
            systemOpenURL(url)
        }
    }

    /// Step 4 of issue 123: every module can hand Tasks a task through the registry, Mail tells it about
    /// replies, and a task's link opens its source the way a search result does. Only the app sees every
    /// module, so the wiring lives here.
    private func connectTasks(_ registry: ModuleRegistry) {
        let maker = registry.taskMaker
        mail.taskMaker = maker
        messages.taskMaker = maker
        photos.taskMaker = maker
        reader?.taskMaker = maker
        web?.taskMaker = maker
        social?.taskMaker = maker
        social?.readerAttachments = registry.readerAttachments
        social?.receiver = registry.receiver(for: .social)
        tasks?.replyWatchers = [MailReplyWatcher(model: mail)]
        // Tasks and the Calendar set alarms through the registry, never by importing the Clock (issue 204).
        tasks?.alarmMaker = registry.alarmMaker
        tasks?.onOpenSource = { await openSource($0, from: .tasks) }
        tasks?.linkSearch = { UniversalSearch(searchers: allSearchers(registry)) }
        tasks?.linkHitVisible = { isHomeSearchHitVisible($0) }
        tasks?.sourceAvailability = { taskSourceAvailability($0) }
        clock?.sourceAvailability = { taskSourceAvailability($0) }
        clock?.onOpenSource = { await openSource($0, from: .clock) }
        calendar?.onOpenLinked = { item in
            guard item.module == .tasks || item.module == .contacts, let module = item.module else { return }
            show(SearchHit(module: module, itemID: item.id, title: item.title))
        }
    }

    private func taskSourceAvailability(_ source: TaskSource) -> TaskSourceAvailability {
        guard contentSession != nil else { return .unavailable }
        let present: Bool?
        switch source.module {
        case .mail:
            let current = mail.current
            present = current.hasConversation(source.itemID)
        case .photos: present = photos.hasItem(source.itemID)
        case .reader:
            if DriveSearcher.parse(source.itemID) != nil { return reader == nil ? .unavailable : .available }
            if let room = SharedDocSearcher.room(from: source.itemID) {
                guard let shared = reader?.shared, shared.phase == .ready else { return .unavailable }
                return TaskSourceAvailability(localPresence: shared.doc(room) != nil)
            }
            present = reader?.hasItem(source.itemID)
        case .messages: present = messages.hasConversation(source.itemID)
        case .tasks:
            guard let id = UUID(uuidString: source.itemID) else { return .missing }
            guard let tasks, tasks.phase == .ready else { return .unavailable }
            present = tasks.tasks.contains { $0.id == id }
        case .calendar:
            let result = calendar?.taskSourceAvailability(source) ?? .unavailable
            return result == .missing && account?.sync?.status == .syncing ? .unavailable : result
        case .contacts:
            guard let id = UUID(uuidString: source.itemID) else { return .missing }
            guard let contacts, contacts.phase == .ready else { return .unavailable }
            if let card = contacts.card(id) { return TaskSourceAvailability(localPresence: !card.isDeleted) }
            present = contacts.unreadable == 0 ? false : nil
        case .web:
            guard source.webURL != nil else { return .missing }
            return web == nil ? .unavailable : .available
        case .social:
            guard let id = UUID(uuidString: source.itemID) else { return .missing }
            return social?.taskSourceAvailability(id) ?? .unavailable
        case .hiking:
            guard let hiking, hiking.phase == .ready else { return .unavailable }
            present = hiking.hasItem(source.itemID)
        default: return .unavailable
        }
        if present == false, account?.sync?.status == .syncing { return .unavailable }
        return TaskSourceAvailability(localPresence: present)
    }

    /// Pages saved from Safari's share sheet go into Reader once it's open.
    private func takeSharedLinks() async {
        guard let registry, reader != nil else { return }
        if await ShareSetup.takeLinks(into: registry.receiver(for: .web)) > 0 { await reader?.load() }
    }

    private func openSource(_ source: TaskSource, from presenter: ModuleID) async -> TaskSourceAvailability? {
        guard let session = contentSession, open == presenter else { return nil }
        let request = UUID()
        taskSourceRequest = request
        if source.module == .social, let id = UUID(uuidString: source.itemID) {
            let ref = ContentRef(module: .social, kind: .post, id: id, keyRef: .plain, preview: .init(title: ""))
            let result = await openSocialSource(ref, from: presenter, session: session) { taskSourceRequest == request }
            guard taskSourceRequest == request, contentSession == session, open == presenter else { return nil }
            if result == .available { bringUp(.social) }
            return result
        }
        let result: TaskSourceAvailability
        if source.module == .calendar, let calendar {
            result = await calendar.resolveTaskSource(source)
            guard !Task.isCancelled, taskSourceRequest == request, contentSession == session,
                  self.calendar === calendar, open == .tasks else { return nil }
        } else {
            result = taskSourceAvailability(source)
        }
        if result == .available {
            if let url = source.webURL {
                web?.open(url)
                bringUpWeb()
            } else {
                show(source.hit)
            }
        }
        return result
    }

    private func openSocialSource(
        _ ref: ContentRef, from presenter: ModuleID?, session: ContentSession,
        whileCurrent: @MainActor () -> Bool
    ) async -> TaskSourceAvailability {
        if social == nil { social = makeSocial() }
        guard let model = social else { return .unavailable }
        let revision = sharedAccessRevision
        return await model.openLinkedPost(ref, revision: revision) {
            !Task.isCancelled && open == presenter && contentSession == session && social === model
                && revision == sharedAccessRevision && whileCurrent()
        }
    }

    private var sharedAccessRevision: [UUID] {
        [contentRevision, messages.sharedContentRevision] + (social.map { [$0.sharedAudienceRevision] } ?? [])
    }

    /// A chat shows the group invitations waiting from the person it's with; Groups still answers them.
    private var chatGroupInvites: ChatGroupInvites? {
        guard let model = groups else { return nil }
        return ChatGroupInvites(
            from: { handle in
                model.invites.filter { $0.inviter?.lowercased() == handle.lowercased() && !model.pendingChannels.contains($0) }.map { invite in
                    // The server leaves the role out of most invitations, so a missing one doesn't make it unusable.
                    let role = model.inviteRoles[invite], link = model.verifiedLinkInvites[invite]
                    let usable = model.confirmedInvites.contains(invite)
                    return ChatGroupInvite(
                        id: invite.room, groupName: link?.groupName, inviter: handle, role: role?.name, seatEnds: model.seatEnds(invite),
                        state: model.joining == invite ? .joining : usable && !model.failedJoins.contains(invite) ? .waiting : .unusable
                    )
                }
            },
            decline: { room in
                guard let invite = model.invites.first(where: { $0.room == room }) else { return }
                await model.decline(invite)
            },
            review: {
                open = nil
                model.answeringInvites = true
            }
        )
    }

    /// Messages asks Social to resolve and open shared posts using the current account's own access.
    private func connectSharedContent() {
        messages.sharedContent = SharedContentHooks(
            resolve: { ref, author in
                guard ref.module == .social, let session = contentSession else { return .unavailable(author: author) }
                if social == nil { social = makeSocial() }
                guard let model = social else { return .failed }
                let result = await model.sharedCard(ref, author: author)
                guard session == contentSession, social === model else { return .unavailable(author: author) }
                return result
            },
            revision: { sharedAccessRevision },
            beat: { sharedAccess.beat },
            open: { ref, author in
                guard open == .messages, let session = contentSession, let model = social else {
                    return .unavailable(author: author)
                }
                let revision = sharedAccessRevision
                let failure = await model.openShared(ref, author: author, revision: revision) {
                    !Task.isCancelled && open == .messages && session == contentSession && social === model
                        && revision == sharedAccessRevision
                }
                if failure == nil { bringUp(.social) }
                return failure
            },
            openAuthor: { name in
                guard open == .messages, contentSession != nil else { return }
                if social == nil { social = makeSocial() }
                social?.requestedProfile = name
                bringUp(.social)
            },
            resolveRoom: { link in await linkedRoomCard(link, opening: false) ?? .failed },
            openRoom: { link in await linkedRoomCard(link, opening: true) }
        )
    }

    @ViewBuilder private func messageListPage(_ link: SharedRoomLink) -> some View {
        if let lists = sharedLists, let list = lists.list(link.room),
           list.list?.id == link.item, !list.isClosed, list.isEncrypted,
           let own = lists.own, list.member(own)?.isInvited == false {
            let members = list.members.filter { !$0.isInvited }
            let everyone = members.allSatisfy { $0.role.canEdit }
            ChatListPage(title: list.displayName,
                         detail: "\(members.count) people · " + (everyone ? "everyone can edit" : lists.canEdit(link.room) ? "you can edit" : "view and comment"),
                         rows: messageListRows(list, lists), activity: messageListActivity(list, lists),
                         people: members.map { lists.name(of: $0.username) }, editable: lists.canEdit(link.room) && list.isComplete,
                         close: { messageList = nil }, fullList: {
                messageList = nil
                lists.requestedLinkedRoom = link.room
                bringUp(.tasks)
            }, toggle: { task in
                guard lists === sharedLists, messageList == link, lists.canEdit(link.room) else { return }
                await lists.toggle(task, in: link.room)
            }, comment: { task, text in
                guard lists === sharedLists, messageList == link else { return false }
                return await lists.comment(text, on: task, in: link.room)
            })
            .overlay(alignment: .top) {
                if let notice = lists.notice { StateBanner(notice, systemImage: "exclamationmark.circle").onTapGesture { lists.notice = nil } }
            }
        } else {
            EmptyCard("This list isn’t available", systemImage: "lock")
                .sheetHeader("Shared list", onClose: { messageList = nil })
        }
    }

    private func messageListRows(_ list: SharedListState, _ lists: SharedListsModel) -> [ChatListPage.Row] {
        list.liveTasks.map { row in
            let person = list.assignee(of: row)
            let due = row.task.when?.start(in: .current).formatted(.dateTime.weekday(.wide))
            let line = [person.map { lists.shortName(of: $0) }, due].compactMap { $0 }.joined(separator: " · ")
            return ChatListPage.Row(id: row.id, title: row.task.title,
                                    name: person == lists.own ? "" : person.map { lists.name(of: $0) } ?? "",
                                    detail: line, done: row.task.isCompleted, photo: person.flatMap { lists.photo(of: $0) })
        }
    }

    private func messageListActivity(_ list: SharedListState, _ lists: SharedListsModel) -> [ChatListPage.Event] {
        var events: [(Date, String, String)] = list.comments.map { ($0.date, $0.author, lists.shortName(of: $0.author) + ": “" + $0.text + "”") }
        for event in list.activity where event.kind == .ticked {
            guard let title = list.tasks[event.taskID]?.task.title else { continue }
            events.append((event.date, event.actor, lists.shortName(of: event.actor) + " finished " + title))
        }
        return events.sorted { $0.0 > $1.0 }.map { date, actor, text in
            ChatListPage.Event(name: lists.name(of: actor), text: text, time: date.formatted(date: .omitted, time: .shortened),
                               photo: lists.photo(of: actor))
        }
    }

    private func linkedRoomCard(_ link: SharedRoomLink, opening: Bool) async -> SharedCardState? {
        guard let session = contentSession, !opening || open == .messages else { return .unavailable(author: nil) }
        let membership = messages.sharedContentRevision
        let docs = reader?.shared
        let lists = sharedLists
        do {
            let card = switch link.kind {
            case .doc: try await docs?.linkedCard(link, opening: opening)
            case .list: try await lists?.linkedCard(link, opening: opening)
            }
            guard !Task.isCancelled, session == contentSession, membership == messages.sharedContentRevision,
                  docs === reader?.shared, lists === sharedLists,
                  let card, !opening || open == .messages else { return .unavailable(author: nil) }
            guard opening else { return .live(card) }
            switch link.kind {
            case .doc: docs?.requestedLinkedRoom = link.room
            case .list:
                messageList = link
                return nil
            }
            bringUp(link.kind.module)
            return nil
        } catch SharedRoomError.notAllowed, SharedRoomError.notEncrypted {
            return .unavailable(author: nil)
        } catch {
            return .failed
        }
    }

    /// App-local references open in the current account's module. Received chat cards have their own resolver.
    /// Who and what the @ picker offers: your contacts with a Totality username, then public profiles, and
    /// your own Reader docs and task lists by title, all read on this device.
    private var mentionSuggestions: MentionSuggestions? {
        guard let account = contentSession?.owner, let registry else { return nil }
        let people = registry.people
        let providers = [ModuleID.reader, .tasks].compactMap { registry.provider(of: $0) }
        let shelf = mentionShelf
        return MentionSuggestions(
            people: { typed in
                // On this phone only: what's typed after @ may be a private doc's title, so it never goes to a
                // server. Anyone else can still be mentioned by typing their whole @username.
                let found: [ProfileSuggestion] = (people?.people(matching: typed, limit: 6) ?? []).compactMap { card in
                    card.username.map { ProfileSuggestion(handle: $0, displayName: card.nickname ?? card.name) }
                }
                return Array(found.prefix(5))
            },
            items: { typed in
                await shelf.matching(typed, owner: account) {
                    var items: [MentionItem] = []
                    for provider in providers {
                        guard let refs = try? await provider.attachable() else { continue }
                        items += refs.map { ref in
                            MentionItem(
                                mention: .item(module: ref.module, kind: ref.kind, id: ref.id, title: ref.preview.title),
                                detail: ref.module == .reader ? "Reader" : "Tasks"
                            )
                        }
                    }
                    return items + (await Self.mentionEvents(registry).map { event in
                        MentionItem(
                            mention: .item(module: .calendar, kind: .event, id: MentionText.eventID(for: event.id), title: event.title),
                            detail: event.start.formatted(date: .abbreviated, time: .omitted)
                        )
                    })
                }
            },
            name: { handle in
                people?.person(username: handle).map { $0.nickname ?? $0.name }
            }
        )
    }

    /// The events `@` can name: last month's to a year ahead, soonest first. A timed task is Tasks' to offer.
    private static func mentionEvents(_ registry: ModuleRegistry) async -> [AgendaItem] {
        let now = Date()
        let day: TimeInterval = 86_400
        return await registry.agenda(from: now - 30 * day, to: now + 365 * day)
            .filter { $0.module == nil }
            .sorted { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
    }

    /// Shares a mentioned doc or list with a chat's people the way Reader and Tasks share: it moves into its own
    /// end-to-end encrypted room (the private copy goes to Recently Deleted), and the room's card comes back
    /// to send in the chat.
    private var mentionSharing: MentionSharing? {
        guard contentSession != nil else { return nil }
        let reader = reader
        return MentionSharing { mention, people, role in
            guard case .item(.reader, .note, let id, _) = mention, !people.isEmpty, let reader,
                  let item = reader.items.first(where: { $0.id == id && $0.kind == .note }) else { return nil }
            let invitees = Dictionary(people.map { ($0, role) }, uniquingKeysWith: { first, _ in first })
            guard let room = await reader.share(item, with: invitees),
                  let doc = reader.shared?.docs.first(where: { $0.room == room })?.docID,
                  let link = SharedRoomLink(kind: .doc, room: room, item: doc) else { return nil }
            return link.messageText
        }
    }

    /// A tapped mention: a person's profile, one of your things where it lives, or a date to act on.
    private func openMention(_ mention: Mention) {
        switch mention {
        case .person(let handle):
            linkedProfile = LinkedProfile(username: handle)
        case .item(.calendar, _, let id, _):
            guard let registry else { return }
            Task {
                if let event = await Self.mentionEvents(registry).first(where: { MentionText.eventID(for: $0.id) == id }) {
                    show(SearchHit(module: .calendar, itemID: event.id, title: event.title))
                } else {
                    reminderProblem = MentionText.cannotOpen
                }
            }
        case .item(let module, let kind, let id, let title):
            let provider = registry?.provider(of: module)
            Task {
                let yours = (try? await provider?.attachable())?.contains { $0.id == id } ?? false
                if yours {
                    show(ContentRef(module: module, kind: kind, id: id, keyRef: .crk(objectID: id), preview: .init(title: title)))
                } else {
                    reminderProblem = MentionText.cannotOpen
                }
            }
        case .date:
            mentionedDate = mention
        }
    }

    /// A task on the mentioned day, that exact year and day.
    private func remindMe(year: Int, month: Int, day: Int, label: String) {
        mentionedDate = nil
        guard let tasks else { return }
        Task {
            let added = await tasks.add("Reminder: \(label)", in: .anytime)
            guard let task = added.first else {
                reminderProblem = "Couldn't add the reminder. Try again from Tasks."
                return
            }
            guard let taskDay = Self.taskDay(year: year, month: month, day: day, calendar: tasks.calendar) else { return }
            await tasks.schedule(task.id, .day(taskDay, evening: false))
            // A reminder, not only a date: 9 that morning, or the next hour if that's passed today.
            let time = Self.reminderTime(year: year, month: month, day: day, now: Date())
            if let time { await tasks.addReminder(task.id, .at(taskDay, time)) }
            let saved = tasks.tasks.first { $0.id == task.id }
            if saved?.when != taskDay || (time != nil && saved?.reminders.isEmpty != false) {
                reminderProblem = "The reminder was added to Tasks, but its day or alert didn't save. Check it in Tasks."
            } else if time != nil {
                await tasks.refreshReminderAccess()
                if !tasks.reminderAccess.timeWorks {
                    reminderProblem = "Added to Tasks, but notifications are off for Totality, so it won't ring. Turn them on in Settings."
                }
            }
        }
    }

    /// When a "Remind me that day" alert goes off: 9:00, or for today after that, the next whole hour.
    /// Nil for a day that's over, which has nothing left to remind about.
    static func reminderTime(year: Int, month: Int, day: Int, now: Date, calendar: Calendar = .autoupdatingCurrent) -> TaskTime? {
        guard let start = gregorianStart(year: year, month: month, day: day, in: calendar) else { return nil }
        let today = calendar.startOfDay(for: now)
        if start > today { return TaskTime(hour: 9) }
        guard start == today else { return nil }
        let hour = calendar.component(.hour, from: now) + 1
        return hour < 9 ? TaskTime(hour: 9) : TaskTime(hour: hour)
    }

    /// The start of a date mention's day (always Gregorian) in the phone's time zone.
    static func gregorianStart(year: Int, month: Int, day: Int, in calendar: Calendar = .autoupdatingCurrent) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// That day as Tasks counts days, in the phone's own calendar.
    static func taskDay(year: Int, month: Int, day: Int, calendar: Calendar) -> TaskDay? {
        gregorianStart(year: year, month: month, day: day, in: calendar).map { TaskDay($0, in: calendar) }
    }

    private func show(_ ref: ContentRef) {
        guard contentSession != nil else { return }
        if [.reader, .contacts, .hiking, .health, .tasks, .photos, .web].contains(ref.module) {
            guard registry?.handler(for: ref) != nil, ref.keyRef == .crk(objectID: ref.id) else { return }
        }
        switch ref.module {
        case .news:
            if showingSearch {
                pendingNewsRef = ref
                showingSearch = false
            } else {
                openNewsArticle(ref)
            }
        case .social:
            if social == nil { social = makeSocial() }
            social?.requestedPost = ref.id
            bringUp(.social)
        case .reader:
            if let from = open, from != .reader, !showingSearch {
                let chat = from == .messages ? messages.openedChat : nil
                reader?.goBack = {
                    guard open == .reader else { return }
                    if let chat { messages.requestedChat = chat }
                    open = from
                }
            }
            reader?.requestedItem = ref.id
            bringUp(.reader)
        case .contacts:
            contacts?.requestedCard = ref.id
            bringUp(.contacts)
        case .tasks:
            guard ref.kind == .task else { return }
            tasks?.requestedTask = ref.id
            bringUp(.tasks)
        case .photos:
            photos.requestedItem = ref.id
            bringUp(.photos)
        case .web:
            guard let provider = registry?.handler(for: ref) as? WebModule,
                  let session = contentSession, let model = web else { return }
            let presenter = open
            Task {
                let bookmark = try? await provider.bookmark(for: ref)
                guard !Task.isCancelled, contentSession == session, web === model, open == presenter else { return }
                guard let bookmark else {
                    calendar?.notice = "This attachment is no longer available."
                    return
                }
                model.openFromHome(bookmark)
                bringUpWeb()
            }
        case .hiking:
            hiking?.requestHike(ref)
            bringUp(.hiking)
        case .health:
            health?.requestWorkout(ref)
            bringUp(.health)
        default:
            return
        }
    }

    private func openNewsArticle(_ ref: ContentRef) {
        guard let session = contentSession, let currentNews = news, let currentWeb = web else { return }
        let provider = registry?.handler(for: ref) as? any ArticleLinkProvider
        let request = UUID()
        let presenter = open
        newsOpenRequest = request
        Task {
            let url = await provider?.articleURL(for: ref)
            guard !Task.isCancelled, newsOpenRequest == request, contentSession == session,
                  news === currentNews, web === currentWeb, open == presenter, !showingSearch else { return }
            guard let url else {
                showsUnavailableArticle = true
                return
            }
            bringUpWeb(visit: currentWeb.openInPrivateTab(url))
        }
    }

    /// Contacts hands people over to Messages, Mail and Social, and lends Mail and Messages its names, all
    /// through the registry or the app. Nothing is sent without the person's press in that module.
    private func connectContacts(_ model: ContactsModel, registry: ModuleRegistry) {
        messages.people.lookup = registry.people
        model.contactCopyReceiver = registry.receiver(for: .contacts)
        model.roomsForUsername = { [weak messages] username in
            Set((messages?.chats ?? []).filter {
                $0.canLinkCalendarCall && $0.otherPerson == MessagesUsername.matrixID(username)
            }.map(\.id))
        }
        model.onMailContactCopy = { [weak model] text in
            guard let model, contacts === model, contentSession != nil else { return }
            mail.current.requestedContactCopy = text
            bringUp(.mail)
        }
        model.onMessage = { [weak model] name in
            startLinkedChat(name) { [weak model] message in
                guard let model, contacts === model else { return }
                if open == nil { homeChatNotice = message }
                else { model.notice = message }
            }
        }
        model.onMail = { addresses in
            mail.current.requestedRecipients = addresses
            bringUp(.mail)
        }
        model.onProfile = { name in
            if social == nil { social = makeSocial() }
            social?.requestedProfile = name
            bringUp(.social)
        }
    }

    private var suggestedContactEditor: (@MainActor @Sendable (ContactSeed) -> AnyView)? {
        guard contentSession != nil, let contacts else { return nil }
        return { seed in AnyView(SuggestedContactEditor(model: contacts, seed: seed)) }
    }

    private func chatSharePresenter(from presenter: ModuleID?) -> ChatSharePresenter? {
        guard let session = contentSession else { return nil }
        return { request, asDraft in
            let stageDraft: (@MainActor (String) -> Bool)?
            if asDraft, let text = request.text {
                stageDraft = { chat in
                    guard messages.stageContactDraft(text, in: chat, owner: session.owner) else { return false }
                    bringUp(.messages)
                    return true
                }
            } else {
                stageDraft = nil
            }
            return AnyView(ModuleChatShareSheet(
                messages: messages, request: request, session: session,
                isCurrent: { contentSession == session && open == presenter }, openDraft: stageDraft
            ))
        }
    }

    /// Puts a book, file or doc in one of your groups' Docs. Nil when you don't run a group.
    private var groupFilePresenter: GroupFilePresenter? {
        guard let session = contentSession, let groups, let source = registry?.readerAttachments,
              groups.groups.contains(where: { groups.canCreateDocs(in: $0) }) else { return nil }
        return { item in
            AnyView(AddToGroupSheet(model: groups, item: item, source: source) { group in
                guard contentSession == session else { return }
                open = nil
                homeGroup = group.room
            })
        }
    }

    private var groupDocPresenter: GroupDocPresenter? {
        // Offered before the groups have loaded: the sheet loads them, and says when you run none.
        guard let session = contentSession, let groups else { return nil }
        return { writing in
            AnyView(AddDocToGroupSheet(model: groups, writing: writing) { group in
                guard contentSession == session else { return }
                open = nil
                homeGroup = group.room
            })
        }
    }

    private var photoCopySaver: (any PhotoCopySaver)? {
        guard let session = contentSession, photos.account == session.owner else { return nil }
        let destination = photos
        return SessionPhotoCopySaver(photos: destination, isCurrent: {
            contentSession == session && photos === destination
        })
    }

    private var lentPersonCard: PersonCard? {
        guard let account else { return nil }
        return { username, onClose in personCard(username, account: account, onClose: onClose) }
    }

    /// One card for a person, wherever they're met: the one Messages shows. Signed out, it says to sign in.
    private func personCard(_ username: String, account: AccountModel, onClose: @escaping () -> Void) -> AnyView {
        guard contentSession != nil else {
            return AnyView(OtherProfileView(model: account, username: username, onDone: onClose))
        }
        let own = username.lowercased() == followedUsername?.lowercased()
        return AnyView(PersonSheet(username: username, people: messages.people, onMessage: own ? nil : {
            onClose()
            startLinkedChat(username) { problem in if let problem { reminderProblem = problem } }
        }))
    }

    private func startLinkedChat(_ name: String, storyHeart: Bool = false, feedback: @escaping @MainActor (String?) -> Void) {
        let presenter = open
        let session = contentSession
        guard let session else {
            feedback("Sign in to Totality to use Messages.")
            return
        }
        feedback(nil)
        Task {
            await messages.connectForLinkedChatIfNeeded()
            guard contentSession == session, open == presenter else { return }
            let result = await messages.startChatFromLink(with: name)
            guard contentSession == session, open == presenter else { return }
            switch result {
            case .success(let chat):
                if storyHeart, !messages.stageContactDraft("❤️", in: chat, owner: session.owner) {
                    feedback("Couldn't open a reply to that story.")
                    return
                }
                messages.requestedChat = chat
                bringUp(.messages)
            case .failure(let error):
                feedback(error.message)
            }
        }
    }

    /// Every module the home search looks in. Always covers all searchers (FIND-01).
    private func homeSearchers(_ registry: ModuleRegistry) -> [any ModuleSearcher] {
        allSearchers(registry)
    }

    /// Every module's searcher, including ones hidden from Home, for Add link.
    private func allSearchers(_ registry: ModuleRegistry) -> [any ModuleSearcher] {
        var searchers = registry.searchers + [MessagesSearcher(model: messages), MailSearcher(model: mail), PhotosSearcher(model: photos)]
        if let web { searchers.append(WebSearcher(model: web)) }
        if let social { searchers.append(SocialSearcher(model: social)) }
        // Linked Google Drive folders, in the Reader's group.
        if let drive = reader?.drive { searchers += drive.searchers }
        if let shared = reader?.shared { searchers.append(SharedDocSearcher(model: shared)) }
        return searchers
    }

    private func isHomeSearchHitVisible(_ hit: SearchHit) -> Bool {
        if hit.module == .reader, let room = SharedDocSearcher.room(from: hit.itemID) {
            return contentSession != nil && reader?.shared?.isStillIn(room) == true
        }
        guard hit.module == .social else { return true }
        guard contentSession != nil, let id = UUID(uuidString: hit.itemID) else { return false }
        return social?.searchablePost(id) != nil
    }

    /// Only the module that found a result knows what its ID means, so it goes back there to open.
    private func show(_ hit: SearchHit) {
        // After bringUp, which waits for the sheet to go when it's still up.
        defer { showingSearch = false }
        guard contentSession != nil else { return }
        if hit.module == .groups, let query = PublicGroupsSearcher.query(from: hit.itemID) {
            PublicGroupsRouter.shared.showSearch(query)
            return
        }
        switch hit.module {
        case .reader:
            if DriveSearcher.parse(hit.itemID) != nil {
                reader?.requestedDriveHit = hit.itemID
            } else if let room = SharedDocSearcher.room(from: hit.itemID) {
                reader?.shared?.requestedLinkedRoom = room
            } else {
                reader?.requestedItem = UUID(uuidString: hit.itemID)
            }
        case .calendar: calendar?.requestedHit = hit
        case .messages: messages.requestedChat = hit.itemID
        case .mail:
            if let message = MailMessageReference(itemID: hit.itemID) {
                mail.current.request(message)
            } else if let id = UUID(uuidString: hit.itemID) {
                mail.current.requestFromSearch(id)
            } else { return }
        case .photos: photos.requestedItem = UUID(uuidString: hit.itemID)
        case .tasks: tasks?.requestedTask = UUID(uuidString: hit.itemID)
        case .clock: clock?.requestRow(hit.itemID)
        case .weather: weather?.requestedPlace = UUID(uuidString: hit.itemID)
        case .contacts: contacts?.requestedCard = UUID(uuidString: hit.itemID)
        case .hiking: hiking?.requestedItem = hit.itemID
        case .player: music?.requestedItemID = hit.itemID
        case .news:
            guard let id = UUID(uuidString: hit.itemID) else { return }
            SearchRecents.shared.record(hit)
            show(ContentRef(module: .news, kind: .newsArticle, id: id, keyRef: .plain, preview: .init(title: hit.title)))
            return
        case .social:
            guard let social else { return }
            social.requestedSearchPost = UUID(uuidString: hit.itemID)
        case .web:
            guard let url = URL(string: hit.itemID) else { return }
            web?.open(url)
        default: return
        }
        // Only what really opened goes under Recent.
        SearchRecents.shared.record(hit)
        bringUp(hit.module)
    }
}

private enum ContentProblem {
    case keyMissing, keyUnavailable, signedOut

    var title: String {
        switch self {
        case .keyMissing: "Your key isn't on this device"
        case .keyUnavailable: "This didn't open"
        case .signedOut: "Sign in to see yours"
        }
    }

    var detail: String {
        switch self {
        case .keyMissing:
            "Your items are here, still encrypted, but the key that opens them isn't. Totality has left them untouched and won't make a new key over them."
        case .keyUnavailable:
            "Totality couldn't reach this device's key, and it won't replace one it can't read. Go back and try again."
        case .signedOut:
            "Each account on this iPhone has its own notes, calendar and tasks. Sign in to open yours."
        }
    }
}

/// A module's full-screen message, with the way back home.
/// See `RootView.sharedAccess`.
@MainActor @Observable
private final class SharedAccess {
    var revision = UUID()
    /// Changes on the app's refresh beat, when a card on screen looks again.
    var beat = UUID()
    var social: SocialModel?
}

private struct ModuleMessage: View {
    let systemImage: String
    let title: String
    let detail: String
    var onSignIn: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            Image(systemName: systemImage)
                .font(Typeface.display)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            Text(title)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
            Text(detail)
                .font(Typeface.body)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
            if let onSignIn {
                Button("Sign in", action: onSignIn)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.accent.color)
                    .padding(.top, Space.s3)
            }
            Button("Home", action: onClose)
                .font(Typeface.callout)
                .foregroundStyle(theme.accent.color)
                .padding(.top, onSignIn == nil ? Space.s3 : 0)
        }
        .padding(Space.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
    }
}

private struct LinkedProfile: Identifiable {
    let username: String
    var id: String { username }
}

/// The open module, as a cover's item.
private struct OpenModule: Identifiable {
    let id: ModuleID
}

private struct ContentSheets<ShareSheet: View, AskSheet: View>: ViewModifier {
    let share: Binding<PendingChatShare?>
    let ask: Binding<AskTotalityTarget?>
    let askAction: AskTotalityAction
    let shareSheet: (PendingChatShare) -> ShareSheet
    let askSheet: (AskTotalityTarget) -> AskSheet

    func body(content: Content) -> some View {
        content
            .sheet(item: share, content: shareSheet)
            .sheet(item: ask, content: askSheet)
            .environment(\.askTotality, askAction)
    }
}

private struct AskTotalityTarget: Identifiable {
    let id = UUID()
    let context: AIAskContext?
    /// Asks from inside a module start by summarizing what's on screen; Home's Ask opens blank.
    var summarizes = true
    /// Words from Search, waiting in the field.
    var prompt = ""
}

private enum SearchCreateRequest {
    case task(String), note(String), ask(String)
}

private struct NewTaskRequest: Identifiable {
    let id = UUID()
    let title: String
    var list: UUID?
}

#if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
private struct VoiceWatchKey: Equatable {
    let service: ObjectIdentifier?
    /// Names too, since a call says who it's from before Messages has opened.
    let chats: [String: String]
    let blocked: [String]
}

private struct PeopleCallsKey: Equatable {
    let contacts: ObjectIdentifier?
    let owner: String?
    let canCall: Bool
}
#endif

/// The recovery key page over Home, full screen as it was drawn.
private struct KeyRequest: ViewModifier {
    @Binding var isPresented: Bool
    let backup: BackupModel?
    let onDone: () -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(isPresented: $isPresented) { page }
        #else
        content.sheet(isPresented: $isPresented) { page }
        #endif
    }

    @ViewBuilder private var page: some View {
        if let backup { NeedsKeyPage(model: backup, onDone: onDone) }
    }
}

/// Wires Account callbacks whenever Account opens, the content session changes, or sign-in state flips.
private struct AccountHookListeners: ViewModifier {
    let showingAccount: Bool
    let contentSession: ContentSession?
    let accountPhase: AccountModel.Phase?
    let onWire: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: showingAccount) { _, showing in
                if showing { onWire() }
            }
            .onChange(of: contentSession) {
                onWire()
            }
            .onChange(of: accountPhase) {
                onWire()
            }
    }
}

/// Words written for a group this person has since left: offered once to copy, then dropped.
private struct StrandedDraftAlert: ViewModifier {
    let groups: GroupsModel?

    func body(content: Content) -> some View {
        content.alert("Your post wasn’t sent", isPresented: Binding(
            get: { groups?.strandedDraft != nil }, set: { _ in }
        ), presenting: groups?.strandedDraft) { draft in
            Button("Copy") {
                Clipboard.copy(draft.text)
                Task { await groups?.dropDraft(draft.id) }
            }
            Button("Discard", role: .destructive) { Task { await groups?.dropDraft(draft.id) } }
        } message: { draft in
            Text(draft.text)
        }
    }
}

#if DEBUG
/// The made-up Groups pages a launch route shows. Whole pages fill the screen, as when they're opened for real.
private struct DebugGroupPages: ViewModifier {
    @Binding var page: RootView.DebugGroupPage?

    private func shown(full: Bool) -> Binding<RootView.DebugGroupPage?> {
        Binding(get: { page.flatMap { DebugGroupsPreview.fullPages.contains($0.id) == full ? $0 : nil } },
                set: { page = $0 })
    }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: shown(full: true)) { item in
                DebugGroupsPreview.samplePage(item.id) { page = nil }
                    .background(Backdrop().ignoresSafeArea())
            }
            .sheet(item: shown(full: false)) { item in
                if ["newgroup", "invite", "joinlink"].contains(item.id) {
                    DebugGroupsPreview.samplePage(item.id) { page = nil }
                } else {
                    DebugGroupsPreview.samplePage(item.id) { page = nil }
                        .presentationDetents(DebugGroupsPreview.detents(for: item.id))
                }
            }
    }
}
#endif
