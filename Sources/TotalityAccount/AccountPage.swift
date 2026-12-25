import SwiftUI
import TotalityCore
import TotalityUI

/// The private Account page, with a link to the public profile and grouped settings.
struct AccountPage: View {
    let model: AccountModel
    let username: String
    let activity: AccountActivity?
    let onOpenActivity: ((ModuleID) -> Void)?
    var opensRecoveryKey = false
    let onClose: () -> Void
    @State private var editing = false
    @State private var settingUpTwoFactor = false
    @State private var showingRecoveryKey = false
    @State private var openedRecoveryKey = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Account", backTitle: "Close", onBack: onClose) {
                HeaderButton("Edit profile", systemImage: "pencil") { editing = true }
                    .disabled(model.profile == nil)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)

            ScrollViewReader { proxy in
                ScrollView {
                    settings
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s4)
                }
                .topScrollFade()
                .onChange(of: model.notice) {
                    guard model.notice != nil else { return }
                    withMotion(Motion.snappy) { proxy.scrollTo(Self.noticeID, anchor: .bottom) }
                }
            }
        }
        .background(Backdrop())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(isPresented: $editing) {
            EditProfileView(model: model) { editing = false }
        }
        .navigationDestination(isPresented: $settingUpTwoFactor) {
            if let twoFactor = model.twoFactor { TwoFactorScreen(model: twoFactor) }
        }
        .navigationDestination(isPresented: $showingRecoveryKey) {
            if let backup = model.backup { BackupView(model: backup) }
        }
        .onAppear { if opensRecoveryKey, !openedRecoveryKey { openedRecoveryKey = true; showingRecoveryKey = true } }
        .task { await model.twoFactor?.load() }
    }

    private var settings: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Metric.tileGap) {
            NavigationLink { ProfileScreen(model: model) } label: {
                ProfileCard(profile: model.profile, username: username)
            }
            .buttonStyle(SoftPress())

            if let twoFactor = model.twoFactor, twoFactor.showsPrompt {
                TwoFactorPrompt(model: twoFactor) { settingUpTwoFactor = true }
            }

            SettingsGroup("Security") {
                if let backup = model.backup {
                    NavigationLink { BackupView(model: backup) } label: {
                        SettingsRow("Recovery key", value: Self.recoveryValue(backup))
                    }
                }
                NavigationLink { DevicesScreen(model: model) } label: {
                    SettingsRow("Devices", value: model.deviceRegistered ? "This device added" : "Not added")
                }
                NavigationLink { SyncScreen(model: model) } label: {
                    SettingsRow("Sync", value: Self.syncValue(model.sync))
                }
                NavigationLink { ChangePasswordScreen(model: model) } label: {
                    SettingsRow("Change password", value: nil)
                }
                if let twoFactor = model.twoFactor {
                    NavigationLink { TwoFactorScreen(model: twoFactor) } label: {
                        SettingsRow("Two-factor authentication", value: twoFactor.statusLabel)
                    }
                }
            }

            SettingsGroup("App") {
                NavigationLink { ThemePickerView() } label: {
                    SettingsRow("Appearance", value: ThemeStore.shared.choice.name)
                }
                NavigationLink { NotificationsSettingsView() } label: {
                    SettingsRow("Notifications", value: NotificationHub.shared.preferences.quietHoursOn ? "Quiet hours on" : nil)
                }
                OpenLinksRow()
            }

            if let storage = model.storage {
                SettingsGroup("Storage") {
                    NavigationLink { StorageScreen(model: storage) } label: {
                        SettingsRow("Used", value: storage.sealed.quota?.line)
                    }
                }
            }

            if let activity {
                AccountActivityCard(activity: activity, metric: .reading, onOpenActivity: onOpenActivity)
                AccountActivityCard(activity: activity, metric: .music, onOpenActivity: onOpenActivity)
            }

            Label("Only you see this page", systemImage: "lock.fill")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)

            SignOutButton(isWorking: model.isWorking) { Task { await model.signOut() } }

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

    static func recoveryValue(_ backup: BackupModel) -> String? {
        if backup.isKeyHere, backup.phase != .notSetUp { return "On this iPhone" }
        return switch backup.phase {
        case .ready: "Not on this iPhone"
        case .notSetUp: "Not backed up"
        case .needsKey: "Needed"
        case .checking, .working: nil
        default: nil
        }
    }

    private static func syncValue(_ sync: SyncModel?) -> String {
        guard let sync, sync.isAvailable else { return "Off" }
        switch sync.status {
        case .syncing: return "Syncing"
        case .failed: return "Didn't finish"
        case .idle:
            guard let last = sync.lastSynced else { return "Not yet" }
            return last.ago()
        }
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
                    // Two lines: joined with a dot, the address wrapped and left the dot hanging (sim walkthrough).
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

/// A titled, raised group of rows.
private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        GlassGroup {
            SectionLabel(title)
                .padding(.top, Space.s2)
            content
        }
    }
}

private struct OpenLinksRow: View {

    var body: some View {
        let theme = Theme.current
        let preferences = Bindable(LinkPreferences.shared)
        let title = Text("Open links in").font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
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

/// The full-width glass action at the bottom of Account.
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
            .foregroundStyle(theme.textPrimary.color)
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

// MARK: - The screens the rows open

/// The public profile's photo, name and bio, with Edit and Share, and a way to see it as others do in Social.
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
        .navigationDestination(isPresented: $sharing) {
            ShareProfileView(model: model) { sharing = false }
        }
    }
}

private struct DevicesScreen: View {
    let model: AccountModel
    @State private var confirmingSignOutOthers = false
    @State private var signedOutOthers = false

    var body: some View {
        DetailScreen(title: "Devices") {
            if case .signedIn(let username) = model.phase {
                AccountDetail(text: "Signed in as \(username).")
            }
            AccountDetail(text: model.deviceRegistered ? "This device is added to your account." : "This device isn't added to your account yet.")
            if let browsers = model.browsers {
                BrowsersSection(model: browsers)
            }
            if let pairing = model.pairing {
                GlassGroup {
                    NavigationLink { PairBrowserScreen(model: pairing) } label: {
                        SettingsRow("Pair a browser", value: nil)
                    }
                    .buttonStyle(.plain)
                }
            }
            HeaderPill(
                signedOutOthers ? "Other devices signed out" : "Sign out all other devices",
                systemImage: "rectangle.portrait.and.arrow.right",
                expands: true
            ) {
                confirmingSignOutOthers = true
            }
            .disabled(model.isWorking)
            if let notice = model.notice {
                AccountDetail(text: notice)
            }
        }
        .refreshable { await model.browsers?.load() }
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
}

private struct ChangePasswordScreen: View {
    let model: AccountModel
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirm = ""
    @State private var signOutOthers = true
    @State private var done = false

    var body: some View {
        DetailScreen(title: "Change password") {
            if done {
                StateBanner("Password updated", systemImage: "checkmark.circle")
                HeaderPill("Done", isProminent: true, expands: true) { dismiss() }
            } else {
                SecureField("", text: $current, prompt: placeholder("Current password"))
                    .font(Typeface.body)
                    .raisedField()
                SecureField("", text: $next, prompt: placeholder("New password"))
                    .font(Typeface.body)
                    .raisedField()
                SecureField("", text: $confirm, prompt: placeholder("Confirm new password"))
                    .font(Typeface.body)
                    .raisedField()
                Toggle("Sign out other devices", isOn: $signOutOthers)
                    .font(Typeface.body)
                    .itemCard()
                AccountDetail(text: "Your password only signs you in. It never unlocks or derives your encryption keys.")
                if let notice = model.notice {
                    StateBanner(notice, systemImage: "exclamationmark.circle")
                }
                HeaderPill(model.isWorking ? "Updating…" : "Change password", isProminent: true, expands: true) {
                    let cur = current, updated = next, check = confirm, out = signOutOthers
                    Task {
                        if await model.changePassword(current: cur, new: updated, confirmation: check, signOutOthers: out) {
                            current = ""; next = ""; confirm = ""
                            done = true
                        }
                    }
                }
                .disabled(model.isWorking || current.isEmpty || next.isEmpty || confirm.isEmpty)
            }
        }
        .onDisappear { current = ""; next = ""; confirm = "" }
    }
}

/// Devices › Browsers: every browser paired with the website, each with Remove (mockup approved direction, 2026-11-19).
private struct BrowsersSection: View {
    let model: BrowsersModel
    @State private var confirming: WebBrowser?

    var body: some View {
        GlassGroup {
            VStack(alignment: .leading, spacing: Space.s2) {
                SectionLabel("Browsers")
                switch model.phase {
                case .loading:
                    LoadingCard("Browsers", status: "Loading connected browsers")
                case .failed(let text):
                    AccountDetail(text: text)
                case .loaded(let list) where list.isEmpty:
                    AccountDetail(text: "No browsers are signed in. Pair one to use Totality on a computer.")
                case .loaded(let list):
                    VStack(spacing: 0) {
                        ForEach(list) { browser in row(browser) }
                    }
                    AccountDetail(text: "Every browser you paired. Removing one signs it out of the website and ends Messages there.")
                }
                if let message = model.message { AccountDetail(text: message) }
            }
            .padding(.vertical, Space.s2)
        }
        .task { await model.load() }
        .confirmationDialog(confirming.map { "Remove \($0.label)?" } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible, presenting: confirming) { browser in
            Button("Remove browser", role: .destructive) { Task { await model.remove(browser) } }
            Button("Cancel", role: .cancel) {}
        } message: { browser in
            Text("\(BrowsersModel.lastActive(browser.lastSeen)). It's signed out of the website and Messages within 5 minutes, or the next time it opens, and its message keys are deleted from your account. To use it again, sign in and pair it with this iPhone. Removing can't make a browser forget what it already opened.")
        }
    }

    private func row(_ browser: WebBrowser) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: "laptopcomputer")
                .font(Typeface.headline)
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(browser.label).font(Typeface.body.weight(.semibold)).foregroundStyle(theme.textPrimary.color)
                Text(BrowsersModel.lastActive(browser.lastSeen) + (browser.matrixDevice == nil ? "" : " · Messages on"))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            if model.removing == browser.id {
                ProgressView()
                    .accessibilityLabel("Removing \(browser.label)")
            } else {
                HeaderPill("Remove") { confirming = browser }
                    .disabled(model.removing != nil)
                    .accessibilityLabel("Remove \(browser.label)")
            }
        }
        .padding(.vertical, Space.s3)
    }
}

private struct SyncScreen: View {
    let model: AccountModel
    @State private var settingUp = false

    var body: some View {
        DetailScreen(title: "Sync") {
            AccountDetail(text: model.sync?.isAvailable == true
                ? "Your notes, files, and events sync between your devices, encrypted. Signing out leaves them on this device, and event reminders keep showing."
                : "Set up your recovery key to sync your notes, files, and events. Signing out leaves them on this device, and event reminders keep showing.")
            if model.sync?.isAvailable != true, let backup = model.backup {
                HeaderPill("Recovery key", systemImage: "key", isProminent: true, expands: true) { settingUp = true }
                    .navigationDestination(isPresented: $settingUp) { BackupView(model: backup) }
            }
            if let sync = model.sync, let summary = sync.summary {
                AccountDetail(text: summary)
                ForEach(Array(sync.failureDetails.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                AccountButton(title: "Sync now", isWorking: sync.status == .syncing) { Task { await sync.syncNow() } }
                if sync.heldRemovals > 0 {
                    HeaderPill("Remove those \(sync.heldRemovals) items here too", expands: true) { Task { await sync.applyHeldRemovals() } }
                        .disabled(sync.status == .syncing)
                }
            }
        }
    }
}

private struct StorageScreen: View {
    let model: StorageModel

    var body: some View {
        DetailScreen(title: "Storage") {
            StorageSection(model: model)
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
