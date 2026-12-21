import SwiftUI
import TotalityCore
import TotalityUI

/// The private Account page, with a link to the public profile and grouped settings.
struct AccountPage: View {
    let model: AccountModel
    let username: String
    let activity: AccountActivity?
    let onOpenActivity: ((ModuleID) -> Void)?
    let onClose: () -> Void
    @State private var editing = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Account", backTitle: "Home", onBack: onClose) {
                HeaderButton("Edit profile", systemImage: "pencil") { editing = true }
                    .disabled(model.profile == nil)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)

            ScrollViewReader { proxy in
                ScrollView {
                    settings
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Metric.tileGap)
                }
                .topScrollFade()
                .onChange(of: model.notice) {
                    guard model.notice != nil else { return }
                    withMotion(Motion.snappy) { proxy.scrollTo(SignInForm.noticeID, anchor: .bottom) }
                }
            }
        }
        .background(Backdrop())
        .navigationTitle("Account")
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(isPresented: $editing) {
            EditProfileView(model: model) { editing = false }
        }
    }

    private var settings: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Metric.tileGap) {
            NavigationLink { ProfileScreen(model: model) } label: {
                ProfileCard(profile: model.profile, username: username)
            }
            .buttonStyle(SoftPress())

            SettingsGroup("Security") {
                if let backup = model.backup {
                    NavigationLink { BackupView(model: backup) } label: {
                        SettingsRow("Recovery key", value: Self.recoveryValue(backup.phase))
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
                NavigationLink { TwoFactorScreen() } label: {
                    SettingsRow("Two-factor authentication", value: TwoFactorPolicy.statusLabel(enabled: false, isPublicGroupManager: false))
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
                    .id(SignInForm.noticeID)
            }
        }
        .buttonStyle(.plain)
    }

    private static func recoveryValue(_ phase: BackupModel.Phase) -> String? {
        switch phase {
        case .ready: "Saved"
        case .notSetUp: "Not set up"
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
            return last.formatted(.relative(presentation: .named))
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
                    ProfilePicture(url: url, diameter: Metric.headerButton)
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

struct AccountSectionLabel: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .textCase(.uppercase)
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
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
            AccountSectionLabel(title)
                .padding(.top, Space.s2)
            content
        }
    }
}

/// One row in a group: its name, its current value, and a chevron.
private struct SettingsRow: View {
    let title: String
    let value: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, value: String?) {
        self.title = title
        self.value = value
    }

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            layout {
                Text(title)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textPrimary.color)
                if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s2) }
                if let value {
                    Text(value)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Chevron()
        }
        .padding(.vertical, Space.s2)
        .frame(minHeight: Metric.headerButton)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct OpenLinksRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let preferences = Bindable(LinkPreferences.shared)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
            : AnyLayout(HStackLayout(spacing: Space.s3))
        return layout {
            Text("Open links in")
                .font(Typeface.tileRow)
                .foregroundStyle(theme.textPrimary.color)
            if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s2) }
            FilterPills(LinkOpenPreference.allCases, selection: preferences.destination) { $0.title }
                .accessibilityLabel("Open links in")
        }
        .padding(.vertical, Space.s2)
        .frame(minHeight: Metric.headerButton)
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityHidden(true)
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
        .navigationTitle("Your profile")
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
                    if await model.signOutOtherDevices() { signedOutOthers = true }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every other signed-in phone and browser will need your password to sign in again. Loaded paired browsers are removed too; check Browsers above if Messages stays connected on another browser. This device stays signed in.")
        }
    }
}

private struct TwoFactorScreen: View {
    var body: some View {
        DetailScreen(title: "Two-factor") {
            StateBanner("Not enabled on server", systemImage: "lock.shield")
            AccountDetail(text: TwoFactorPolicy.requirementMessage(isPublicGroupManager: false))
            AccountDetail(text: "Server-side 2FA enrollment, enforcement for public-group owners/admins, and recovery-key reset are not enabled on this deployment yet.")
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
                AccountSectionLabel("Browsers")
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
                Button("Remove") { confirming = browser }
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.accent.color)
                    .padding(.horizontal, Space.s3)
                    .padding(.vertical, Space.s2)
                    .neumorphic(.raised, in: Capsule())
                    .disabled(model.removing != nil)
                    .accessibilityLabel("Remove \(browser.label)")
            }
        }
        .padding(.vertical, Space.s3)
    }
}

private struct SyncScreen: View {
    let model: AccountModel

    var body: some View {
        DetailScreen(title: "Sync") {
            AccountDetail(text: model.sync?.isAvailable == true
                ? "Your notes, files, and events sync between your devices, encrypted. Signing out leaves them on this device, and event reminders keep showing."
                : "Set up your recovery key to sync your notes, files, and events. Signing out leaves them on this device, and event reminders keep showing.")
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
                    Button("Remove those \(sync.heldRemovals) items here too") { Task { await sync.applyHeldRemovals() } }
                        .font(Typeface.callout)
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
        .navigationTitle(title)
    }
}
