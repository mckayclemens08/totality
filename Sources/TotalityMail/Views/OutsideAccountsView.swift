import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// Google's own sign-in page, in the system's sign-in sheet. It shares Safari's sign-ins, so someone
/// already signed in to Google there just picks their account.
@MainActor
func webSignIn(_ session: WebAuthenticationSession) -> OutsideWebSignIn {
    { page, scheme in
        try await session.authenticate(using: page, callbackURLScheme: scheme, preferredBrowserSession: .shared)
    }
}

/// iCloud and Gmail accounts beside the Totality address: each one's honest label, its Send switch,
/// and Remove. Adding one opens `OutsideAddAccountView`.
struct OutsideAccountsView: View {
    let model: OutsideAccountsModel
    let onDone: () -> Void

    @State private var adding = false
    @State private var removing: OutsideAccount?
    @State private var renewing: OutsideAccount?
    /// What else removing `removing` ends, found before the question is asked.
    @State private var removingAlsoEnds: Set<GoogleUse> = []
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    content
                    if model.phase == .ready, model.accounts.contains(where: { $0.provider == .gmail }) {
                        GmailPushSettingsView()
                    }
                    if let notice = model.notice {
                        Text(notice)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.danger.color)
                    }
                    if model.phase == .ready, model.canAddMore {
                        Button {
                            adding = true
                        } label: {
                            Label("Add account", systemImage: "plus")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.accent.color)
                                .padding(Space.s3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if model.phase == .ready {
                        Text(OutsideWording.problem(.tooMany, provider: .icloud))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Outside accounts", close: "Done", onClose: onDone)
        }
        .tint(theme.accent.color)
        .task { await model.load() }
        .sheet(isPresented: $adding) {
            OutsideAddAccountView(model: model) { adding = false }
                #if os(macOS)
                .frame(minWidth: Space.s8 * 7, minHeight: Space.s8 * 7)
                #endif
        }
        .sheet(item: $renewing) { account in
            OutsideRenewView(model: model, account: account) { renewing = nil }
        }
        .confirmationDialog("Remove \(removing?.address ?? "this account")?", isPresented: isRemoving, titleVisibility: .visible, presenting: removing) { account in
            Button("Remove account", role: .destructive) {
                Task { await model.remove(account) }
            }
        } message: { account in
            Text(OutsideWording.removing(account, alsoEnds: removingAlsoEnds))
        }
    }

    @ViewBuilder
    private var content: some View {
        let theme = Theme.current
        switch model.phase {
        case .loading:
            HStack(spacing: Space.s2) {
                ProgressView()
                Text("Opening your accounts…")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        case .failed:
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Your outside accounts couldn't be opened on this device.")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                HeaderPill("Try again") { Task { await model.load() } }
            }
        case .ready:
            if model.accounts.isEmpty {
                Text(OutsideWording.none)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
            ForEach(model.accounts) { account in
                row(account)
            }
        }
    }

    private func row(_ account: OutsideAccount) -> some View {
        let theme = Theme.current
        let isBusy = model.busy.contains(account.id)
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(account.provider.name)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                    Text(account.address)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if isBusy { ProgressView().controlSize(.small) }
            }
            Text(OutsideWording.kept(by: account.provider))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if account.provider == .gmail {
                HeaderPill("Sign in again") {
                    let signIn = webSignIn(webAuthenticationSession)
                    Task { await model.allowChanges(account, signingIn: signIn) }
                }
                .disabled(isBusy)
            } else {
                HeaderPill("Sign in again") { renewing = account }
                    .disabled(isBusy)
            }
            if account.provider == .gmail, GmailPushSettings.shared.isOn, GmailWatchBook.shared.needsAllow(account.id) {
                Text(OutsideWording.instantNeedsAllow)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HeaderPill("Allow instant Gmail") {
                    let signIn = webSignIn(webAuthenticationSession)
                    Task { await model.allowInstant(account, signingIn: signIn) }
                }
                .disabled(isBusy)
            }
            if !account.keepsInStep {
                Text(OutsideWording.readOnly)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HeaderPill("Allow changes") {
                    let signIn = webSignIn(webAuthenticationSession)
                    Task { await model.allowChanges(account, signingIn: signIn) }
                }
                .disabled(isBusy)
            }
            Toggle(OutsideWording.sendSwitch, isOn: Binding(
                get: { account.canSend },
                set: { on in
                    let signIn = webSignIn(webAuthenticationSession)
                    Task { await model.setSending(account, on: on, signingIn: signIn) }
                }
            ))
            .font(Typeface.callout)
            .foregroundStyle(theme.textPrimary.color)
            .disabled(isBusy)
            Text(account.canSend ? OutsideWording.sent(through: account.provider) : OutsideWording.sendSwitchOff(account.provider))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            HeaderPill("Remove account", isDestructive: true) {
                Task {
                    removingAlsoEnds = await model.alsoEnds(account)
                    removing = account
                }
            }
            .disabled(isBusy)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
    }

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }
}

/// Where the provider makes an app password, and its help.
private struct AppPasswordLinks: View {
    let provider: OutsideProvider

    var body: some View {
        if let page = provider.appPasswordPage {
            Link(destination: page) {
                Label("Make an app password", systemImage: "key")
                    .font(Typeface.callout)
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity)
            }
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        }
        if let help = provider.appPasswordHelp {
            Link("Apple's help on app passwords", destination: help)
                .font(Typeface.caption)
        }
    }
}

/// A new app password for an account already here. Its address can't change, and its mail stays.
struct OutsideRenewView: View {
    let model: OutsideAccountsModel
    let account: OutsideAccount
    let onDone: () -> Void

    @State private var password = ""
    @State private var problem: String?

    private var isBusy: Bool { model.busy.contains(account.id) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(account.address)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    AppPasswordLinks(provider: account.provider)
                    SecureField("App password", text: $password, prompt: .prompt("App password"))
                        .autocorrectionDisabled()
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .raisedField()
                        .disabled(isBusy)
                        .onSubmit(save)
                    if let problem {
                        Text(problem)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isBusy { ProgressView("Checking with \(account.provider.name)…").font(Typeface.caption) }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Sign in again", close: "Cancel", isCloseDisabled: isBusy, onClose: close) {
                HeaderPill("Sign in", isProminent: true, action: save).disabled(isBusy || password.isEmpty)
            }
        }
        .tint(theme.accent.color)
        .onDisappear { password = "" }
    }

    private func save() {
        guard !isBusy, !password.isEmpty else { return }
        let secret = password
        problem = nil
        Task {
            problem = await model.renew(account, appPassword: secret)
            if problem == nil { close() }
        }
    }

    private func close() {
        password = ""
        onDone()
    }
}

/// Gmail signs in on Google's own page. iCloud asks for the address and an app password. Either way the
/// provider checks it before anything is kept.
struct OutsideAddAccountView: View {
    let model: OutsideAccountsModel
    let onDone: () -> Void

    @State private var provider = OutsideProvider.gmail
    @State private var address = ""
    @State private var password = ""
    @State private var problem: String?
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    FilterPills(OutsideProvider.allCases, selection: $provider) { $0.name }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Provider")
                    .disabled(model.isAdding)
                    VStack(alignment: .leading, spacing: Space.s2) {
                        ForEach(OutsideWording.howToAdd(provider), id: \.self) { line in
                            Text(line)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if provider.signsInWithGoogle {
                            Text(OutsideWording.googleUnverified)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if provider.signsInWithGoogle {
                        googleButton
                    } else {
                        appPasswordFields
                    }
                    if let problem {
                        Text(problem)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.danger.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.isAdding {
                        HStack(spacing: Space.s2) {
                            ProgressView()
                            Text("Checking with \(provider.name)…")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Add account", close: "Cancel", isCloseDisabled: model.isAdding, onClose: close) {
                if !provider.signsInWithGoogle {
                    HeaderPill("Add", isProminent: true, action: add)
                        .disabled(model.isAdding || address.isEmpty || password.isEmpty)
                }
            }
        }
        .tint(theme.accent.color)
        .onChange(of: provider) { problem = nil }
    }

    private var googleButton: some View {
        let theme = Theme.current
        return Button(action: addGoogle) {
            Label("Sign in with Google", systemImage: "person.crop.circle")
                .font(Typeface.headline)
                .foregroundStyle(theme.accent.color)
                .padding(Space.s3)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .disabled(model.isAdding)
    }

    @ViewBuilder
    private var appPasswordFields: some View {
        AppPasswordLinks(provider: provider)
        field {
            TextField("Address", text: $address, prompt: .prompt("Address"))
                .textContentType(.emailAddress)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
        }
        field {
            SecureField("App password", text: $password, prompt: .prompt("App password"))
                .autocorrectionDisabled()
        }
    }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textPrimary.color)
            .raisedField()
            .disabled(model.isAdding)
    }

    private func addGoogle() {
        problem = nil
        let signIn = webSignIn(webAuthenticationSession)
        Task {
            switch await model.addGoogle(signingIn: signIn) {
            case .added: close()
            case .cancelled: break
            case .failed(let said): problem = said
            }
        }
    }

    private func add() {
        let chosen = provider, typed = address, secret = password
        problem = nil
        Task {
            problem = await model.add(chosen, address: typed, appPassword: secret)
            if problem == nil { close() }
        }
    }

    /// The password leaves the screen's memory with the screen.
    private func close() {
        password = ""
        onDone()
    }
}
