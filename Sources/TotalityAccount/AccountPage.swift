import SwiftUI
import TotalityCore
import TotalityUI

/// The private Account page matching the approved mockup (2026-12-26).
struct AccountPage: View {
    let model: AccountModel
    let username: String
    let activity: AccountActivity?
    let onOpenActivity: ((ModuleID) -> Void)?
    var opensRecoveryKey = false
    var showsInShell = false
    #if DEBUG
    var debugRoute: String? = nil
    #endif
    let onClose: () -> Void
    @State private var units = AppUnits()
    @State private var editing = false
    @State private var settingUpTwoFactor = false
    @State private var showingRecoveryKey = false
    @State private var enrollingReset = false
    @State private var openedRecoveryKey = false
    @State private var confirmingSignOut = false
    @State private var showingAppearance = false
    #if DEBUG
    @State private var showingChangePasswordDebug = false
    @State private var showingShareProfileDebug = false
    @State private var debugDestination: String?
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if showsInShell {
                HStack(alignment: .center, spacing: Space.s3) {
                    Text("Account")
                        .font(Typeface.hero)
                        .foregroundStyle(Theme.current.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    HeaderButton("Edit profile", systemImage: "pencil") { editing = true }
                        .disabled(model.profile == nil)
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s1)
            } else {
                ModuleHeader("Account", backTitle: "Close", onBack: onClose) {
                    HeaderButton("Edit profile", systemImage: "pencil") { editing = true }
                        .disabled(model.profile == nil)
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    settings
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s4)
                        .padding(.bottom, showsInShell ? MainNavBar.height + Space.s6 : Space.s4)
                    #if DEBUG
                    Color.clear.frame(height: 0).id(Self.bottomID)
                    #endif
                }
                .topScrollFade()
                .onChange(of: model.notice) {
                    guard model.notice != nil else { return }
                    withMotion(Motion.snappy) { proxy.scrollTo(Self.noticeID, anchor: .bottom) }
                }
                #if DEBUG
                .task(id: debugRoute) {
                    guard debugRoute == "bottom" else { return }
                    try? await Task.sleep(for: .milliseconds(350))
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
                #endif
            }
        }
        .background(Backdrop())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .onAppear { units = AppUnits.stored(in: model.unitsDefaults) }
        .onReceive(NotificationCenter.default.publisher(for: AppUnits.changedNotification)) { _ in
            units = AppUnits.stored(in: model.unitsDefaults)
        }
        .navigationDestination(isPresented: $editing) {
            EditProfileView(model: model) { editing = false }
        }
        .navigationDestination(isPresented: $settingUpTwoFactor) {
            if let twoFactor = model.twoFactor { TwoFactorScreen(model: twoFactor) }
        }
        .sheet(isPresented: $enrollingReset) {
            ChangePasswordSheet(model: model, enrolling: true) { enrollingReset = false }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingRecoveryKey) {
            if let backup = model.backup {
                BackupView(model: backup, twoFactor: model.twoFactor, isSheet: true) { showingRecoveryKey = false }
                    .presentationDetents([.fraction(0.72), .large])
            }
        }
        #if DEBUG
        .navigationDestination(item: $debugDestination) { route in
            switch route {
            case "units": UnitsPickerView(defaults: model.unitsDefaults)
            case "delete": DeleteAccountView(model: model, username: username)
            case "delete-scheduled", "delete-cancelled":
                DebugDeletionScreen(cancel: route == "delete-cancelled")
            case "setup-weak":
                DebugWeakPasswordScreen()
            case "storage":
                if let storage = model.storage {
                    StorageScreen(model: storage, onClearCache: model.onClearCache)
                }
            case "sync": SyncScreen(model: model)
            case "privacy": AccountPrivacyPreviewScreen()
            case "connected": ConnectedAccountsScreen(accounts: model.connectedAccounts?() ?? [])
            case "devices": DevicesScreen(model: model)
            case "security": PasswordAndTwoFactorScreen(model: model)
            case "profile": ProfileScreen(model: model)
            case "editprofile": EditProfileView(model: model) { debugDestination = nil }
            case "pairbrowser": PairBrowserScreen(model: DebugPreviewAccount.pairBrowser)
            case "pair-confirm", "tf-setup", "tf-code", "tf-off", "setup-code":
                DebugSecurityScreen(route: route)
            case "readingtime":
                if let activity { AccountActivityDetailHost(activity: activity, onOpenActivity: onOpenActivity) }
            case "twofactor":
                if let twoFactor = model.twoFactor { TwoFactorScreen(model: twoFactor) }
            case "yourein":
                YoureInView(model: model, onStart: {})
            case "setup-welcome":
                SignInFlow(model: DebugPreviewAccount.model, hasInvite: false, start: .welcome)
                    #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    #endif
            case "setup-create":
                SignInFlow(model: DebugPreviewAccount.model, hasInvite: false, start: .create)
            case "setup-signin":
                SignInFlow(model: DebugPreviewAccount.model, hasInvite: false, start: .signIn)
            case "setup-reset":
                SignInFlow(model: DebugPreviewAccount.model, hasInvite: false, start: .newPassword)
            default: EmptyView()
            }
        }
        #endif
        .sheet(isPresented: $showingAppearance) {
            ThemePickerSheet { showingAppearance = false }
        }
        #if DEBUG
        .sheet(isPresented: $showingChangePasswordDebug) {
            ChangePasswordSheet(model: DebugPreviewAccount.model) { showingChangePasswordDebug = false }
                .presentationDetents([.fraction(0.68), .large])
        }
        .sheet(isPresented: $showingShareProfileDebug) {
            ShareProfileView(model: DebugPreviewAccount.model, isSheet: true) { showingShareProfileDebug = false }
                .task { await DebugPreviewAccount.model.loadProfile() }
        }
        #endif
        .sheet(isPresented: $confirmingSignOut) {
            SignOutConfirmSheet(
                unsentCount: model.unsentOutboxCount?() ?? 0,
                isWorking: model.isWorking,
                onSendFirst: {
                    confirmingSignOut = false
                    onClose()
                    model.onSendOutboxFirst?()
                },
                onSignOut: {
                    confirmingSignOut = false
                    Task { await model.signOut() }
                },
                onCancel: { confirmingSignOut = false }
            )
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            if opensRecoveryKey, !openedRecoveryKey {
                openedRecoveryKey = true
                showingRecoveryKey = true
            }
            #if DEBUG
            if let debugRoute, debugDestination == nil {
                if debugRoute == "welcome" {
                    model.showWelcomeAfterSignUp = true
                } else if debugRoute == "signout" {
                    confirmingSignOut = true
                } else if debugRoute == "appearance" {
                    showingAppearance = true
                } else if debugRoute == "recovery" {
                    showingRecoveryKey = true
                } else if debugRoute == "changepassword" {
                    showingChangePasswordDebug = true
                } else if debugRoute == "shareprofile" {
                    showingShareProfileDebug = true
                } else if debugRoute == "bottom" {
                    // Handled by ScrollViewReader task above.
                } else {
                    debugDestination = debugRoute
                }
            }
            #endif
        }
        .task {
            await model.twoFactor?.load()
            await model.loadDevices()
            _ = await model.browsers?.load()
        }
        .task(id: username) { await model.loadDeletionStatus() }
    }

    private var settings: some View {
        let theme = Theme.current
        let unitsSummary = units.fullSummary
        let readingWeek = activity.map { Self.weeklyDuration(for: $0) }
        let deviceCount = max(model.deviceRegistered ? 1 : 0, model.registeredDevices.count) + (model.browsers?.count ?? 0)
        let failedSyncCount = model.sync?.unresolvedCount ?? 0
        let syncFailed = model.sync?.status == .failed || failedSyncCount > 0

        return VStack(alignment: .leading, spacing: Metric.tileGap) {
            NavigationLink { ProfileScreen(model: model) } label: {
                ProfileCard(profile: model.profile, username: username)
            }
            .buttonStyle(SoftPress())

            if let twoFactor = model.twoFactor, twoFactor.showsPrompt {
                TwoFactorPrompt(model: twoFactor) { settingUpTwoFactor = true }
            }

            // ACC-10: One clean line on Account ("Everything's synced", "Ready to sync", or "N things didn't sync").
            GlassGroup {
                NavigationLink { SyncScreen(model: model) } label: {
                    let syncAvailable = model.sync?.isAvailable == true
                    let neverSynced = syncAvailable && model.sync?.lastSynced == nil && !syncFailed && model.sync?.status != .syncing
                    let icon: String = !syncAvailable ? "icloud.slash" : (syncFailed ? "arrow.triangle.2.circlepath" : (neverSynced ? "icloud" : "checkmark"))
                    let tint: Color = !syncAvailable || neverSynced ? theme.textSecondary.color : (syncFailed ? theme.clay.color : theme.pine.color)
                    HStack(spacing: Space.s3) {
                        Image(systemName: icon)
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(tint)
                            .accessibilityHidden(true)
                        Text(Self.syncHeadline(model.sync, failedCount: failedSyncCount))
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        if syncFailed || !syncAvailable || neverSynced { Chevron() }
                    }
                    .frame(minHeight: Metric.headerButton)
                    .padding(.vertical, Space.s1)
                    .contentShape(Rectangle())
                }
            }

            GlassGroup {
                if let backup = model.backup {
                    Button { showingRecoveryKey = true } label: {
                        SettingsRow("Recovery key", value: Self.recoveryValue(backup), systemImage: "key", iconColor: theme.gold.color, hasChevron: false)
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink { PasswordAndTwoFactorScreen(model: model) } label: {
                    SettingsRow("Password and two-factor", value: model.twoFactor?.statusLabel, systemImage: "lock", iconColor: theme.plum.color, hasChevron: false)
                }
                if model.backup?.offersResetEnrollment == true {
                    Button {
                        model.notice = nil
                        enrollingReset = true
                    } label: {
                        SettingsRow("Turn on Forgot password", value: nil, systemImage: "key", iconColor: theme.gold.color)
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink { DevicesScreen(model: model) } label: {
                    SettingsRow("Devices and browsers", value: deviceCount > 0 ? "\(deviceCount)" : nil, systemImage: "iphone", iconColor: theme.blue.color, hasChevron: false)
                }
                if let storage = model.storage {
                    NavigationLink { StorageScreen(model: storage, onClearCache: model.onClearCache) } label: {
                        SettingsRow("Storage", value: Self.unifiedStorageLine(storage), systemImage: "externaldrive", iconColor: theme.teal.color, hasChevron: false)
                    }
                }
            }

            GlassGroup {
                NavigationLink { NotificationsSettingsView() } label: {
                    SettingsRow("Notifications", value: NotificationHub.shared.preferences.quietHoursOn ? "Quiet hours on" : nil, systemImage: "bell", iconColor: theme.clay.color)
                }
                Button { showingAppearance = true } label: {
                    SettingsRow("Appearance", value: ThemeStore.shared.choice.name, systemImage: "eye", iconColor: theme.plum.color, hasChevron: false)
                }
                .buttonStyle(.plain)
                OpenLinksRow()
                NavigationLink { UnitsPickerView(defaults: model.unitsDefaults) } label: {
                    SettingsRow("Units", value: unitsSummary, systemImage: "gearshape", iconColor: theme.textSecondary.color, hasChevron: false)
                }
                NavigationLink { ConnectedAccountsScreen(accounts: model.connectedAccounts?() ?? []) } label: {
                    let count = model.connectedAccounts?().filter { $0.status == "On" }.count ?? 0
                    SettingsRow("Connected accounts", value: count > 0 ? "\(count)" : nil, systemImage: "link", iconColor: theme.blue.color, hasChevron: false)
                }
                if let activity {
                    NavigationLink {
                        AccountActivityDetailHost(activity: activity, onOpenActivity: onOpenActivity)
                    } label: {
                        SettingsRow("Time reading and listening", value: readingWeek, systemImage: "book", iconColor: theme.gold.color, hasChevron: false)
                    }
                }
            }

            GlassGroup {
                NavigationLink { AccountPrivacyPreviewScreen() } label: {
                    SettingsRow("Privacy", value: nil, systemImage: "doc.text", iconColor: theme.textSecondary.color)
                }
            }

            SignOutButton(isWorking: model.isWorking) { confirmingSignOut = true }

            NavigationLink {
                DeleteAccountView(model: model, username: username)
            } label: {
                Text(model.deletionStatus != nil ? "Deletion scheduled" : "Delete account")
                    .font(Typeface.caption.weight(.medium))
                    .foregroundStyle(model.deletionStatus != nil ? theme.danger.color : theme.textSecondary.color)
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TextPress())

            if let notice = model.notice {
                Text(notice)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
                    .id(Self.noticeID)
            }
        }
        .buttonStyle(.plain)
    }

    private static let noticeID = "notice"
    #if DEBUG
    private static let bottomID = "account.bottom"
    #endif

    static func recoveryValue(_ backup: BackupModel) -> String? {
        if backup.isKeyHere, backup.phase != .notSetUp { return "Saved" }
        return switch backup.phase {
        case .ready: "Not on this iPhone"
        case .notSetUp: "Not backed up"
        case .needsKey: "Needed"
        case .checking, .working: nil
        default: nil
        }
    }

    static func syncHeadline(_ sync: SyncModel?, failedCount: Int) -> String {
        guard let sync, sync.isAvailable else { return "Sync off" }
        if sync.status == .syncing { return "Syncing…" }
        if failedCount == 1 { return "1 thing didn’t sync" }
        if failedCount > 1 { return "\(failedCount) things didn’t sync" }
        if sync.status == .failed { return "Sync didn’t finish" }
        guard sync.lastSynced != nil else { return "Not synced yet" }
        return "Everything’s synced"
    }

    static func friendlySyncError(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("postgresterror") || lower.contains("helpers.postgrest") || lower.contains("pgrst") || lower.contains("content_kind") {
            return "Some synced items aren’t supported by the server yet. Your copies stay safe on this iPhone."
        }
        if lower.contains("offline") || lower.contains("network") || lower.contains("timed out") {
            return "Couldn’t reach sync right now. Try again when you’re online."
        }
        if lower.contains("401") || lower.contains("403") || lower.contains("auth") {
            return "Sign in again to resume syncing."
        }
        return raw
    }

    static func unifiedStorageLine(_ storage: StorageModel) -> String? {
        storage.combinedQuota?.line
    }

    private static func weeklyDuration(for activity: AccountActivity) -> String {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let total = (0..<7).reduce(0.0) { sum, offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return sum }
            let day = activity.days[AccountActivity.dayKey(date, calendar: calendar)]
            return sum + (day?.reading ?? 0) + (day?.listening ?? 0)
        }
        guard total >= 60 else { return "0m this week" }
        let minutes = Int(total / 60)
        if minutes < 60 { return "\(minutes)m this week" }
        let hours = minutes / 60
        return "\(hours) hr this week"
    }
}

private extension BrowsersModel {
    var count: Int {
        if case .loaded(let list) = phase { return list.count }
        return 0
    }
}

/// Sign out confirmation sheet warning about unsent outbox items (ACC-14).
private struct SignOutConfirmSheet: View {
    let unsentCount: Int
    let isWorking: Bool
    let onSendFirst: () -> Void
    let onSignOut: () -> Void
    let onCancel: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s4) {
                    Text(unsentCount > 0
                         ? "Your things stay encrypted in your account and on this iPhone. Signing out removes your sign-in, push registration, and recent search history here. \(unsentCount == 1 ? "1 item hasn’t been sent yet." : "\(unsentCount) items haven’t been sent yet.")"
                         : "Your things stay encrypted in your account and on this iPhone. Signing out removes your sign-in, push registration, and recent search history here.")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Space.s2)
                    if unsentCount > 0 {
                        HeaderPill("Send it first", isProminent: true, expands: true, action: onSendFirst)
                    }
                    HeaderPill(isWorking ? "Signing out…" : (unsentCount > 0 ? "Sign out anyway" : "Sign out"), expands: true, isDestructive: true, action: onSignOut)
                        .disabled(isWorking)
                    HeaderPill("Stay signed in", expands: true, action: onCancel)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Sign out?", onClose: onCancel)
        }
    }
}

/// Combined Password and two-factor screen matching the approved mockup.
private struct PasswordAndTwoFactorScreen: View {
    let model: AccountModel
    @State private var changingPassword = false

    var body: some View {
        DetailScreen(title: "Password and two-factor") {
            GlassGroup {
                Button { changingPassword = true } label: {
                    SettingsRow("Change password", value: nil)
                }
                .buttonStyle(.plain)
            }
            if let twoFactor = model.twoFactor {
                GlassGroup {
                    NavigationLink { TwoFactorScreen(model: twoFactor) } label: {
                        SettingsRow("Two-factor", value: twoFactor.statusLabel)
                    }
                    if case .on = twoFactor.phase {
                        NavigationLink { TwoFactorScreen(model: twoFactor, startsMove: true) } label: {
                            SettingsRow("Move to another code app", value: nil)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $changingPassword) {
            ChangePasswordSheet(model: model) { changingPassword = false }
                .presentationDetents([.fraction(0.68), .large])
        }
    }
}

/// Account → Connected accounts (Google, iCloud Mail, Spotify, Bluesky).
private struct ConnectedAccountsScreen: View {
    let accounts: [ConnectedAccountSummary]

    var body: some View {
        let theme = Theme.current
        DetailScreen(title: "Connected accounts") {
            if accounts.isEmpty {
                EmptyCard("No connected accounts", systemImage: "link", detail: "Connect Google, iCloud Mail, Spotify, or Bluesky from Mail, Reader, Music, or Social.")
            } else {
                GlassGroup {
                    ForEach(accounts) { item in
                        HStack(spacing: Space.s3) {
                            Image(systemName: item.icon)
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                                .frame(width: Space.s6)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                Text(item.name)
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textPrimary.color)
                                Text(item.detail)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer(minLength: 0)
                            Text(item.status)
                                .font(Typeface.caption)
                                .foregroundStyle(item.status == "On" ? theme.success.color : theme.textSecondary.color)
                        }
                        .padding(.vertical, Space.s2)
                    }
                }
            }
        }
    }
}

/// Account → Privacy: the main points of usetotality.com/privacy, written into the app so they read offline.
/// `PrivacyTextTests` checks both texts against the outside addresses in the code.
private struct AccountPrivacyPreviewScreen: View {
    private struct Line: Identifiable {
        let name: String
        let detail: String
        var id: String { name }
    }

    private static let others = [
        Line(name: "Public posts and profile", detail: "Not sealed. People signed in to Totality can see your posts for Everyone, likes, comments, who you follow, name, photo and bio."),
        Line(name: "Pages, forms and public groups", detail: "What you publish can be read by anyone with its link. Form answers aren’t sealed until your iPhone adds them. A public group’s listing isn’t sealed."),
        Line(name: "Outside email", detail: "It is readable briefly in memory when it arrives or leaves, then sealed on arrival. A calendar invitation to someone outside Totality is an ordinary email."),
        Line(name: "What our servers know", detail: "Who messages or calls whom, who is in a group’s rooms, when, and how big things are. Not the words."),
        Line(name: "Your recovery key", detail: "Made on your iPhone and kept in its Keychain, and in iCloud Keychain if that’s on. It opens a sealed copy of your keys. Without it and your devices, nobody can get your things back."),
    ]

    private static let companies = [
        Line(name: "Apple", detail: "Alerts. Weather and Music. Maps: places you look up, and your location and an event’s place for “Leave by”."),
        Line(name: "Open-Meteo", detail: "Your area or a city you type, for the forecast."),
        Line(name: "National Weather Service", detail: "Your rough location in the US, for weather warnings."),
        Line(name: "OpenStreetMap", detail: "The area you look for trails in."),
        Line(name: "Wikidata and GDELT", detail: "Words you search news for: Wikidata for publishers, GDELT for topics."),
        Line(name: "News publishers", detail: "That your iPhone asked for their stories and pictures."),
        Line(name: "Google", detail: "What you do with Gmail, Calendar, Photos and Drive once you connect them."),
        Line(name: "iCloud Mail", detail: "Your iPhone reaches your mailbox directly when connected."),
        Line(name: "Spotify, YouTube", detail: "What you search and play there. A music server of your own gets its sign-in and what you play."),
        Line(name: "Bluesky", detail: "Your iPhone asks for its posts unless you turn them off in Social. If you connect an account, also what you like, repost, follow or reply to."),
        Line(name: "Open Food Facts and USDA", detail: "Foods and barcodes you look up, through our server, without your name."),
        Line(name: "Web search", detail: "Your words go through our server to services such as Bing, Brave and Wikipedia, without your name. DuckDuckGo gets them only if you tap to search there."),
        Line(name: "Hugging Face", detail: "Sends the Ask model when you tap Download. What you ask stays on your iPhone."),
        Line(name: "Websites and senders", detail: "A site you open sees your internet address, like any browser. So do senders of mail pictures you load."),
    ]

    private static let servers = [
        Line(name: "Supabase", detail: "Your account, profile photo, public posts and sealed copies of your things."),
        Line(name: "Oracle", detail: "Our server there keeps messages, mail and files, sealed, and public post photos and videos, which aren’t."),
        Line(name: "Cloudflare", detail: "Carries traffic to our server and outside email, so it can see what isn’t sealed as it passes. In some calls, both phones’ addresses, never the sound."),
    ]

    private static let yours = [
        Line(name: "Save copies", detail: "From inside Reader, Hiking, Health, Groups and Ask. There’s no one button for everything yet."),
        Line(name: "Delete your account", detail: "In Account. You have 7 days to cancel, then it’s removed from our servers. Backups let go about a week later."),
        Line(name: "What stays", detail: "Turning something off doesn’t undo what was already sent. Copies other people or companies have stay with them."),
    ]

    var body: some View {
        DetailScreen(title: "Privacy") {
            AccountDetail(text: "What we can’t read: messages, private files, photos, notes, journal, tasks, calendar, health, contacts, hikes, and personal music files.")
            AccountDetail(text: "They’re sealed on your iPhone before upload. People you share them with can read them.")
            section("What others can see", Self.others)
            section("Who else this iPhone talks to", Self.companies)
            section("Where Totality runs", Self.servers)
            section("Take it with you or delete it", Self.yours)
            GlassGroup {
                Link(destination: URL(string: "https://usetotality.com/privacy")!) {
                    SettingsRow("Full privacy policy", value: nil, systemImage: "doc.text", iconColor: Theme.current.textSecondary.color)
                }
                .buttonStyle(TextPress())
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ lines: [Line]) -> some View {
        SectionLabel(title, sentenceCase: true)
        GlassGroup {
            ForEach(lines) { line in
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(line.name)
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.textPrimary.color)
                    Text(line.detail)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.s2)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Combined weekly Reading and listening summary matching `readtime-light.jpg` (ACC-13).
private struct AccountActivityDetailHost: View {
    let activity: AccountActivity
    let onOpenActivity: ((ModuleID) -> Void)?

    var body: some View {
        let theme = Theme.current
        let dailyTotals = Self.dailyTotals(for: activity)
        let peak = dailyTotals.max() ?? 0
        let total = dailyTotals.reduce(0, +)
        ScrollView {
            VStack(spacing: Space.s4) {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text(Self.formattedTotal(total))
                        .font(.custom("Geist", size: 38, relativeTo: .largeTitle).weight(.light))
                        .foregroundStyle(theme.textPrimary.color)
                        .monospacedDigit()
                    Text("this week")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    HStack(alignment: .bottom, spacing: Space.s2) {
                        ForEach(Array(dailyTotals.enumerated()), id: \.offset) { index, seconds in
                            let ratio = peak > 0 ? max(0.16, seconds / peak) : 0.16
                            let isPeak = peak > 0 && seconds == peak && index == dailyTotals.lastIndex(of: peak)
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isPeak ? theme.gold.color : theme.chip.color)
                                .frame(maxWidth: .infinity)
                                .frame(height: 112 * ratio)
                        }
                    }
                    .frame(height: 112, alignment: .bottom)
                    .padding(.top, Space.s2)
                    .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .itemCard()

                Text("Only you can see this.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .pushedHeader("Reading and listening")
    }

    private static func dailyTotals(for activity: AccountActivity) -> [Double] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return (0..<7).reversed().map { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return 0 }
            let day = activity.days[AccountActivity.dayKey(date, calendar: calendar)]
            return (day?.reading ?? 0) + (day?.listening ?? 0)
        }
    }

    private static func formattedTotal(_ seconds: Double) -> String {
        let totalMinutes = Int((seconds / 60).rounded())
        if totalMinutes < 60 { return "\(totalMinutes) min" }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return minutes == 0 ? "\(hours) hr" : "\(hours) hr \(minutes) min"
    }
}

/// The raised card that leads to the public profile.
private struct ProfileCard: View {
    let profile: Profile?
    let username: String

    var body: some View {
        let theme = Theme.current
        let name = profile?.displayName ?? username
        GlassGroup {
            HStack(spacing: Metric.tileGap) {
                if let url = profile?.avatarURL {
                    ProfilePicture(url: url, name: name, diameter: Metric.headerButton)
                        .accessibilityHidden(true)
                } else {
                    PersonFace(photo: nil, name: name, diameter: Metric.headerButton)
                }
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(profile?.displayName ?? "Your profile")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Group {
                        Text("@\(username)")
                        Text(MailDomain.address(for: username))
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Chevron()
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens your public profile")
    }
}

private struct OpenLinksRow: View {
    var body: some View {
        let theme = Theme.current
        let preferences = Bindable(LinkPreferences.shared)
        let title = HStack(spacing: Space.s3) {
            Image(systemName: "globe")
                .font(Typeface.headline.weight(.regular))
                .foregroundStyle(theme.pine.color)
                .frame(width: 24, alignment: .center)
                .fixedIcon()
                .accessibilityHidden(true)
            Text("Open links in").font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
        }
        let pills = FilterPills(LinkOpenPreference.allCases, selection: preferences.destination) { $0.title }
            .accessibilityLabel("Open links in")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s3) {
                title.fixedSize()
                Spacer(minLength: Space.s2)
                pills.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                title
                pills
            }
        }
        .padding(.vertical, Space.s2)
        .frame(minHeight: Metric.headerButton)
    }
}

private struct SignOutButton: View {
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Group {
                if isWorking {
                    ProgressView("Signing out")
                } else {
                    Text("Sign out")
                }
            }
            .font(Typeface.callout)
            .foregroundStyle(theme.danger.color)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
            .neumorphic(.raised, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .disabled(isWorking)
    }
}

// MARK: - Pushed screens

struct ProfileScreen: View {
    let model: AccountModel
    @State private var editing = false
    @State private var sharing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                ProfileSummary(model: model, onEdit: { editing = true }, onShare: { sharing = true })
                if let open = model.onOpenSocialProfile {
                    HeaderPill("See it in Social", systemImage: "person.2", action: open)
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Backdrop())
        .pushedHeader("Your profile")
        .navigationDestination(isPresented: $editing) {
            EditProfileView(model: model) { editing = false }
        }
        .sheet(isPresented: $sharing) {
            ShareProfileView(model: model, isSheet: true) { sharing = false }
        }
    }
}

private struct DevicesScreen: View {
    let model: AccountModel
    @State private var confirmingSignOutOthers = false
    @State private var signedOutOthers = false
    @State private var confirmingDevice: AccountDevice?
    @State private var confirmingBrowser: WebBrowser?
    @State private var pairingBrowser = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                // Approved `devices-light.jpg`: one unified card for this iPhone, other phones, and paired browsers.
                GlassGroup {
                    if !model.registeredDevices.contains(where: { $0.isThisDevice }) {
                        deviceRow(
                            icon: "iphone",
                            title: "This iPhone",
                            subtitle: model.deviceRegistered ? "This device" : "Not added yet",
                            actionTitle: nil,
                            action: nil
                        )
                    }
                    ForEach(model.devicesForDisplay) { device in
                        deviceRow(
                            icon: device.platform == "macos" ? "laptopcomputer" : "iphone",
                            title: device.isThisDevice ? "This iPhone" : device.displayName,
                            subtitle: device.isThisDevice ? "This device" : (device.createdAt.map { "Added \($0.ago())" } ?? ""),
                            actionTitle: device.isThisDevice ? nil : (device.binding == nil ? "Remove" : "Sign out"),
                            action: device.isThisDevice ? nil : { confirmingDevice = device }
                        )
                    }

                    if let browsers = model.browsers, case .loaded(let list) = browsers.phase {
                        ForEach(list) { browser in
                            HStack(spacing: Space.s3) {
                                Image(systemName: "globe")
                                    .font(Typeface.headline)
                                    .foregroundStyle(theme.pine.color)
                                    .frame(width: Space.s5)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                    Text(browser.label)
                                        .font(Typeface.tileRow.weight(.semibold))
                                        .foregroundStyle(theme.textPrimary.color)
                                    Text(BrowsersModel.lastActive(browser.lastSeen))
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                                Spacer(minLength: Space.s2)
                                if browsers.removing == browser.id {
                                    ProgressView().accessibilityLabel("Removing \(browser.label)")
                                } else {
                                    HeaderPill("Remove") { confirmingBrowser = browser }
                                        .disabled(model.isWorking || browsers.removing != nil)
                                        .accessibilityLabel("Remove \(browser.label)")
                                }
                            }
                            .padding(.vertical, Space.s2)
                        }
                    }
                }

                if let browsers = model.browsers, case .failed(let message) = browsers.phase {
                    AccountDetail(text: message)
                }

                if let message = model.browsers?.message { AccountDetail(text: message) }

                Button { confirmingSignOutOthers = true } label: {
                    Text(signedOutOthers ? "Other devices signed out" : "Sign out all the others")
                        .font(Typeface.tileRow.weight(.semibold))
                        .foregroundStyle(theme.danger.color)
                        .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                        .neumorphic(.raised, in: Capsule())
                }
                .buttonStyle(SoftPress())
                .disabled(model.isWorking)

                if let notice = model.notice {
                    AccountDetail(text: notice)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .pushedHeader("Devices and browsers") {
            if model.pairing != nil {
                HeaderButton("Add a browser", systemImage: "barcode.viewfinder") { pairingBrowser = true }
            }
        }
        .navigationDestination(isPresented: $pairingBrowser) {
            if let pairing = model.pairing { PairBrowserScreen(model: pairing) }
        }
        .task {
            await model.loadDevicesAndBrowsers()
        }
        .refreshable {
            await model.loadDevicesAndBrowsers()
        }
        .confirmationDialog(confirmingDevice?.displayName ?? "Device", isPresented: Binding(get: { confirmingDevice != nil }, set: { if !$0 { confirmingDevice = nil } }), titleVisibility: .visible, presenting: confirmingDevice) { device in
            Button(device.binding == nil ? "Remove" : "Sign out", role: .destructive) {
                Task { await model.removeDevice(device) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            if device.binding == nil {
                Text("This only removes the registration. Use Sign out all the others to end older sessions.")
            } else if device.matrixDevice == nil {
                Text("This ends the account session. Messages isn’t linked to this registration. Use Sign out all the others to end other Messages sessions.")
            } else {
                Text("This signs out the account and Messages on this device. Saved copies may remain on it.")
            }
        }
        .confirmationDialog(confirmingBrowser.map { "Remove \($0.label)?" } ?? "", isPresented: Binding(get: { confirmingBrowser != nil }, set: { if !$0 { confirmingBrowser = nil } }), titleVisibility: .visible, presenting: confirmingBrowser) { browser in
            Button("Remove browser", role: .destructive) {
                if let browsers = model.browsers { Task { await browsers.remove(browser) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { browser in
            Text("\(BrowsersModel.lastActive(browser.lastSeen)). It's signed out of the website and Messages within 5 minutes, or the next time it opens, and its message keys are deleted from your account. To use it again, sign in and pair it with this iPhone. Removing can't make a browser forget what it already opened.")
        }
        .confirmationDialog("Sign out all other devices?", isPresented: $confirmingSignOutOthers, titleVisibility: .visible) {
            Button("Sign out other devices", role: .destructive) {
                Task {
                    signedOutOthers = false
                    signedOutOthers = await model.signOutOtherDevices()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This signs out other phones, paired browsers and Messages sessions. This device stays signed in.")
        }
    }

    private func deviceRow(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: icon)
                .font(Typeface.headline)
                .foregroundStyle(theme.blue.color)
                .frame(width: Space.s5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title)
                    .font(Typeface.tileRow.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: Space.s2)
            if let actionTitle, let action {
                HeaderPill(actionTitle, action: action)
                    .disabled(model.isWorking)
            }
        }
        .padding(.vertical, Space.s2)
    }
}

/// Compact Change password bottom sheet matching `chpass-light.jpg` (ACC-08).
private struct ChangePasswordSheet: View {
    let model: AccountModel
    var enrolling = false
    @State private var code = ""
    let onClose: () -> Void
    @State private var current = ""
    @State private var next = ""
    @State private var signOutOthers = true
    @State private var done = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        if done {
                            StateBanner(enrolling ? "Forgot password is on" : "Password updated", systemImage: "checkmark.circle")
                            HeaderPill("Done", isProminent: true, expands: true, action: onClose)
                        } else {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                Text(enrolling ? "Current password" : "Now")
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .padding(.leading, Space.s1)
                                PasswordField(title: "Password", text: $current)
                            }
                            if !enrolling {
                                VStack(alignment: .leading, spacing: Space.s2) {
                                    Text("New")
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                        .padding(.leading, Space.s1)
                                    PasswordField(title: "Password", text: $next, isNew: true)
                                }
                                Toggle("Sign out my other devices", isOn: $signOutOthers)
                                    .font(Typeface.tileRow.weight(.semibold))
                                    .itemCard()
                                AccountDetail(text: "Your messages and files stay open. A password only signs you in.")
                            }
                            if model.needsResetCode {
                                VerificationField(code: $code, prompt: "Authenticator code", modelBusy: model.isWorking) {}
                            }
                            if let notice = model.notice {
                                StateBanner(notice, systemImage: "exclamationmark.circle")
                            }
                        }
                    }
                    .padding(Space.s4)
                }
                if !done {
                    AccountButton(title: enrolling ? "Turn on" : (model.isWorking ? "Changing…" : "Change"), isWorking: model.isWorking) {
                        let cur = current, updated = next, out = signOutOthers, proof = code
                        current = ""
                        code = ""
                        Task {
                            if enrolling {
                                done = await model.turnOnForgotPassword(password: cur, code: proof)
                            } else if await model.changePassword(current: cur, new: updated, confirmation: updated, signOutOthers: out, code: proof) {
                                next = ""
                                done = true
                            }
                        }
                    }
                    .disabled(model.isWorking || current.isEmpty || (!enrolling && next.count < AccountModel.minimumPasswordLength)
                              || (model.needsResetCode && code.count != 6))
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s4)
                }
            }
            .background(Backdrop())
            .sheetHeader(enrolling ? "Turn on Forgot password" : "Change password", onClose: onClose)
        }
        .onDisappear { current = ""; next = ""; code = "" }
    }
}

private struct SyncScreen: View {
    let model: AccountModel
    @State private var settingUp = false
    @State private var confirmingRemovals = false
    @State private var lookingAtRemovals = false

    var body: some View {
        let theme = Theme.current
        DetailScreen(title: "Sync") {
            if let sync = model.sync, sync.isAvailable {
                let failed = sync.unresolvedCount
                StepCard(
                    AccountPage.syncHeadline(sync, failedCount: failed),
                    detail: sync.lastSynced.map { $0.ago() } ?? "Not finished yet",
                    systemImage: failed > 0 || sync.status == .failed ? "arrow.triangle.2.circlepath" : "checkmark",
                    tint: failed > 0 || sync.status == .failed ? theme.clay.color : theme.pine.color
                )
                HeaderPill(sync.status == .syncing ? "Syncing…" : "Sync now", expands: true) {
                    Task { await sync.syncNow() }
                }
                .disabled(sync.status == .syncing)

                if let rejected = sync.lastReport?.rejected, rejected > 0 {
                    Text(rejected == 1 ? "One item couldn’t be opened and was left unchanged." : "\(rejected) items couldn’t be opened and were left unchanged.")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }

                let uniqueErrors = Array(Set(sync.failureDetails.map { AccountPage.friendlySyncError($0) })).sorted()
                ForEach(Array(uniqueErrors.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if sync.heldRemovals > 0 {
                    StepCard(
                        "\(sync.heldRemovals) items were deleted on your other phone",
                        detail: "Kept here until you say",
                        systemImage: "trash"
                    ) {
                        HStack(spacing: Space.s2) {
                            HeaderPill(lookingAtRemovals ? "Hide" : "Look", expands: true) {
                                withMotion(Motion.snappy) { lookingAtRemovals.toggle() }
                            }
                            HeaderPill("Remove \(sync.heldRemovals)", expands: true, isDestructive: true) {
                                confirmingRemovals = true
                            }
                            .disabled(sync.status == .syncing)
                        }
                        if lookingAtRemovals {
                            Text("Your other device deleted \(sync.heldRemovals) synced items. Confirm to apply those deletions here too.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                AccountDetail(text: "Set up your recovery key to sync your notes, files, and events.")
                if let backup = model.backup {
                    HeaderPill("Recovery key", systemImage: "key", isProminent: true, expands: true) { settingUp = true }
                        .navigationDestination(isPresented: $settingUp) { BackupView(model: backup) }
                }
            }

            GlassGroup {
                SectionLabel("Stays on this iPhone", sentenceCase: true)
                    .padding(.top, Space.s2)
                SettingsRow("Ask’s conversations", value: nil)
                SettingsRow("Apple Health", value: nil)
                SettingsRow("Recently opened", value: nil)
            }
        }
        .confirmationDialog(
            "Remove \(model.sync?.heldRemovals ?? 0) items here too?",
            isPresented: $confirmingRemovals,
            titleVisibility: .visible
        ) {
            Button("Remove \(model.sync?.heldRemovals ?? 0) items", role: .destructive) {
                Task { await model.sync?.applyHeldRemovals() }
            }
            Button("Keep them here", role: .cancel) {}
        } message: {
            Text("These items were deleted on another device. Removing them updates this iPhone to match.")
        }
    }
}

private struct StorageScreen: View {
    let model: StorageModel
    var onClearCache: (() async -> Void)? = nil

    var body: some View {
        DetailScreen(title: "Storage") {
            StorageSection(model: model, onClearCache: onClearCache)
        }
    }
}

private struct DetailScreen<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) { content }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Backdrop())
        .pushedHeader(title)
    }
}

#if DEBUG
private struct DebugWeakPasswordScreen: View {
    @State private var preview = DebugPreviewAccount.makeModel()

    var body: some View {
        SignInFlow(weakPasswordModel: preview)
            .task { await DebugPreviewAccount.submitWeakPassword(to: preview) }
    }
}

private struct DebugDeletionScreen: View {
    let cancel: Bool
    @State private var preview = DebugPreviewAccount.deletionModel()

    @State private var prepared = false

    var body: some View {
        Group {
            if prepared {
                DeleteAccountView(model: preview, username: "preview_user")
            } else {
                LoadingCard("Delete account", status: "Checking deletion status")
            }
        }
        .task {
            guard !prepared else { return }
            await preview.restore()
            if cancel {
                await preview.loadDeletionStatus()
                await preview.cancelAccountDeletion()
            }
            prepared = true
        }
    }
}

@MainActor
enum DebugPreviewAccount {
    static func makeModel() -> AccountModel {
        AccountModel(service: Service(), marks: UserDefaults(suiteName: "totality.debug.preview") ?? .standard)
    }

    static func codeSignIn() async -> AccountModel {
        let preview = AccountModel(service: Service(requiresCode: true), marks: UserDefaults(suiteName: "totality.debug.preview") ?? .standard)
        await preview.signIn(username: "preview_user", password: UUID().uuidString)
        return preview
    }

    static let weakPassword = "password1234"
    static func submitWeakPassword(to preview: AccountModel) async {
        await preview.signUp(username: "preview_user", password: weakPassword)
    }

    static func deletionModel() -> AccountModel {
        let preview = makeModel()
        preview.ownedGroups = { [] }
        return preview
    }

    static let model = makeModel()
    static let pairBrowser = PairBrowserModel(
        service: PreviewPairingService(),
        rootKey: { throw PairingServiceError.offline },
        keyIsBackedUp: { false }
    )

    private actor PreviewPairingService: BrowserPairingService {
        func slot(id: UUID) async throws -> PairingSlot { throw PairingServiceError.offline }
        func send(_ sealed: BrowserPairing.Sealed, to id: UUID) async throws { throw PairingServiceError.offline }
    }

    private actor Service: AccountService {
        private let requiresCode: Bool
        init(requiresCode: Bool = false) { self.requiresCode = requiresCode }
        func finishSignIn(code: String) async throws { throw AccountError.wrongCode }
        private var schedule: AccountDeletionStatus? = AccountDeletionStatus(
            scheduledFor: Date().addingTimeInterval(7 * 86_400)
        )
        func fetchAccountDeletionStatus() async throws -> AccountDeletionStatus? { schedule }
        func cancelAccountDeletion() async throws { schedule = nil }
        func requestAccountDeletion(username: Username) async throws -> AccountDeletionStatus {
            let next = AccountDeletionStatus(scheduledFor: Date().addingTimeInterval(7 * 86_400))
            schedule = next
            return next
        }
        func currentUsername() async -> String? { "preview_user" }
        func signUp(username: Username, password: String) async throws {}
        func signIn(username: Username, password: String) async throws {
            if requiresCode { throw AccountError.codeNeeded }
        }
        func registerDevice() async throws {}
        func signOut() async throws -> SignOutResult { .complete }
        func loadProfile() async throws -> Profile { Profile(username: "preview_user", displayName: "Preview User") }
        func saveProfile(displayName: String?, bio: String?, links: [String]) async throws {}
        func updatePhoto(_ jpeg: Data?) async throws -> URL? { nil }
        func webPageIsPublished() async throws -> Bool { true }
        func setWebPage(published: Bool) async throws {}
        func lookUpProfile(_ username: Username) async throws -> PublicProfile? { nil }
        func setUpMessagesAccount() async throws -> String { "preview_user" }
        func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws {}
        func signOutOtherDevices() async throws {}
    }
}
#endif
