import Network
import SwiftUI
import TotalityCore
import TotalityUI

/// Every way in: the first screen, creating an account, signing in, and replacing a forgotten password (approved
/// mockup, 2026-12-25). The full-screen page and the Account sheet both use it. Passwords live only in these views
/// while they're typed, go only to the account server through `AccountModel`, and are cleared as soon as the
/// account changes or the screen goes (non-negotiable 3).
struct SignInFlow: View {
    enum Screen { case welcome, create, signIn, newPassword }

    let model: AccountModel
    let hasInvite: Bool
    /// The sheet's way out. Nil on the full-screen page, which goes back to the first screen.
    let onClose: (() -> Void)?
    @State private var screen: Screen
    @State private var username = ""
    @State private var password = ""
    @State private var recoveryKey = ""
    @State private var keyProblem: String?
    @State private var isOffline = false
    /// The key came from this device, so it goes again once nobody has used it for a while.
    @State private var isKeptKey = false
    /// Its time ran out while it was being used, so it goes as soon as that's over.
    @State private var isKeptKeyDue = false
    @Environment(\.scenePhase) private var scenePhase

    init(model: AccountModel, hasInvite: Bool = false, start: Screen = .welcome, onClose: (() -> Void)? = nil) {
        self.model = model
        self.hasInvite = hasInvite
        self.onClose = onClose
        _screen = State(initialValue: start)
    }

    #if DEBUG
    init(weakPasswordModel model: AccountModel) {
        self.init(model: model, start: .create)
        _username = State(initialValue: "preview_user")
        _password = State(initialValue: DebugPreviewAccount.weakPassword)
    }
    #endif

    var body: some View {
        Group {
            if model.signInStep != .password {
                SignInSecondStep(model: model)
            } else {
                switch screen {
                case .welcome: welcome
                case .create: create
                case .signIn: signIn
                case .newPassword: newPassword
                }
            }
        }
        .tint(Theme.current.accent.color)
        .onSubmit { Task { await submit() } }
        .onChange(of: model.phase) { forget() }
        .onDisappear(perform: forget)
        .onChange(of: scenePhase) { if scenePhase == .background { forgetKeptKey() } }
        .task(id: isKeptKey) {
            guard isKeptKey, (try? await Task.sleep(for: .seconds(120))) != nil else { return }
            forgetKeptKey()
        }
        .task { for await path in NWPathMonitor() { isOffline = path.status == .unsatisfied } }
    }

    private var welcome: some View {
        ZStack {
            SceneArt("sky-sun")
                .ignoresSafeArea()
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.14), location: 0),
                    .init(color: Color.clear, location: 0.45),
                    .init(color: Color.black.opacity(0.32), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Totality")
                    .font(.custom("Geist Serif", size: 68, relativeTo: .largeTitle))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.top, Space.s7)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.s5)
                if let notice = model.notice {
                    Text(notice)
                        .font(Typeface.callout)
                        .foregroundStyle(.white)
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s2)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                }
                if hasInvite {
                    HStack(spacing: Space.s3) {
                        TileIconSquare("person.2", color: Theme.current.plum.color, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("You have a group invitation")
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("It opens as soon as you’re in")
                                .font(Typeface.caption)
                                .foregroundStyle(Color.white.opacity(0.88))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(Space.s3)
                    .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                }
                VStack(spacing: Space.s3) {
                    Button { show(.create) } label: {
                        Text("Create an account")
                            .font(.custom("Geist", size: 17, relativeTo: .headline).weight(.semibold))
                            .foregroundStyle(Color(red: 17/255, green: 17/255, blue: 17/255))
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(SoftPress())

                    Button { show(.signIn) } label: {
                        Text("Sign in")
                            .font(.custom("Geist", size: 17, relativeTo: .headline).weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(Color(red: 17/255, green: 23/255, blue: 32/255, opacity: 0.72), in: Capsule())
                    }
                    .buttonStyle(SoftPress())
                }
                .padding(.bottom, Space.s4)
            }
            .padding(.horizontal, Space.s5)
            .frame(maxWidth: Metric.formWidth, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func labeledField<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(label)
                .font(.custom("Geist", size: 14, relativeTo: .footnote))
                .foregroundStyle(Theme.current.textSecondary.color)
                .padding(.leading, Space.s1)
            field()
        }
    }

    private var create: some View {
        AuthPage(title: "Create account", back: back, isBackDisabled: model.isWorking) {
            if isOffline { offline("Create your account when you’re back.") }
            VStack(alignment: .leading, spacing: Space.s4) {
                labeledField("Username") {
                    UsernameField(text: $username, isBad: model.problemField == .username)
                }
                if model.problemField == .username { problem }
                VStack(alignment: .leading, spacing: Space.s1) {
                    labeledField("Password") {
                        PasswordField(title: "Password", text: $password, isNew: true, isBad: model.problemField == .password)
                    }
                    SmallText("At least \(AccountModel.minimumPasswordLength) characters. Made and saved by your iPhone.")
                        .padding(.horizontal, Space.s1)
                }
                if model.problemField != .username { problem }
            }
            .disabled(model.isWorking)
            SmallText("Your username is also your mail address, and it can’t be changed later. Your password goes only to Totality’s account server.")
        } footer: {
            mainButton("Create account", working: "Creating your account…")
        }
    }

    private var signIn: some View {
        AuthPage(title: "Sign in", back: back, isBackDisabled: model.isWorking) {
            if isOffline { offline("Sign in when you’re back.") }
            VStack(alignment: .leading, spacing: Space.s4) {
                labeledField("Username") {
                    UsernameField(text: $username, isBad: model.problemField == .username)
                }
                labeledField("Password") {
                    PasswordField(title: "Password", text: $password, isBad: model.problemField == .password)
                }
                problem
            }
            .disabled(model.isWorking)
        } footer: {
            mainButton("Sign in", working: "Signing in…")
            HeaderPill("Forgot password", expands: true) { show(.newPassword) }
                .disabled(model.isWorking)
            if onClose != nil {
                link("Create an account") { show(.create) }
            }
        }
    }

    private var newPassword: some View {
        AuthPage(title: "New password", back: back, isBackDisabled: model.isWorking) {
            if isOffline { offline("Set your new password when you’re back.") }
            VStack(alignment: .leading, spacing: Space.s4) {
                // Approved `reset-light.jpg`: lead with the saved recovery key button, then paste alternative.
                Button {
                    Task {
                        let answer = await OwnerCheck.ask("Use your recovery key to set a new password")
                        keyProblem = answer.problem
                        guard answer == .passed else { return }
                        if let kept = keptKey {
                            recoveryKey = kept.encoded
                            isKeptKey = true
                            isKeptKeyDue = false
                        } else {
                            keyProblem = "Enter your username or paste your recovery key below."
                        }
                    }
                } label: {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "key")
                            .font(Typeface.headline.weight(.regular))
                            .foregroundStyle(Theme.current.gold.color)
                            .accessibilityHidden(true)
                        Text("Use the recovery key on this iPhone")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(Theme.current.textPrimary.color)
                        Spacer(minLength: 0)
                    }
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                }
                .buttonStyle(SoftPress())
                if let keyProblem { ProblemText(keyProblem).padding(.horizontal, Space.s2) }

                labeledField("Or paste it") {
                    RecoveryKeyField(typed: $recoveryKey, isBad: model.problemField == .recoveryKey)
                }
                labeledField("New password") {
                    PasswordField(title: "Password", text: $password, isNew: true, isBad: model.problemField == .password)
                }
                labeledField("Username") {
                    UsernameField(text: $username, isBad: model.problemField == .username)
                }
                problem
            }
            .disabled(model.isWorking)
            SmallText("The key stays on this phone. Only proof that you have it is sent.")
        } footer: {
            mainButton("Change password", working: "Saving…")
        }
    }

    /// Not while it's being used.
    private func forgetKeptKey() {
        isKeptKeyDue = isKeptKey && model.isWorking
        guard isKeptKey, !isKeptKeyDue else { return }
        recoveryKey = ""
        isKeptKey = false
    }

    private func offline(_ next: String) -> some View {
        StepCard("You’re offline", detail: next, systemImage: "exclamationmark.triangle", tint: Theme.current.danger.color)
    }

    private var keptKey: RecoveryKey? {
        guard let name = Username(username) else { return nil }
        return model.backup?.savedKey(username: name.value)
    }

    @ViewBuilder private var problem: some View {
        if let notice = model.notice {
            ProblemText(notice)
                .padding(.horizontal, Space.s4)
        }
    }

    private func mainButton(_ title: String, working: String) -> some View {
        HeaderPill(model.isWorking ? working : title, isProminent: true, expands: true) {
            Task { await submit() }
        }
        .allowsHitTesting(!model.isWorking)
    }

    private func submit() async {
        guard !model.isWorking, model.signInStep == .password else { return }
        switch screen {
        case .welcome: break
        case .create: await model.signUp(username: username, password: password)
        case .signIn: await model.signIn(username: username, password: password)
        case .newPassword:
            let isReset = await model.resetPassword(username: username, recoveryKey: recoveryKey, newPassword: password)
            if isKeptKeyDue { forgetKeptKey() }
            guard isReset, model.signInStep == .password else { return }
            if case .signedIn = model.phase { return }
            // The password is new but signing in didn't finish, so only that is left to do.
            recoveryKey = ""
            screen = .signIn
        }
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typeface.callout)
                .underline()
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .disabled(model.isWorking)
    }

    private func show(_ next: Screen) {
        model.notice = nil
        password = ""
        recoveryKey = ""
        withMotion(Motion.smooth) { screen = next }
    }

    private func back() {
        switch screen {
        case .welcome: break
        case .newPassword: show(.signIn)
        case .create where onClose != nil: show(.signIn)
        case .create, .signIn:
            if let onClose { onClose() } else { show(.welcome) }
        }
    }

    private func forget() {
        password = ""
        recoveryKey = ""
    }
}

/// The page a device opens to before anyone has signed in on it, or after signing out (owner,
/// 2026-11-25). Once someone signs in here, the app opens straight to Home from then on.
public struct SignInPage: View {
    private let model: AccountModel
    private let hasInvite: Bool

    public init(model: AccountModel, hasInvite: Bool = false) {
        self.model = model
        self.hasInvite = hasInvite
    }

    public var body: some View {
        if model.showsSetupWelcome {
            NavigationStack {
                YoureInView(model: model, onStart: model.finishWelcome)
            }
        } else {
            SignInFlow(model: model, hasInvite: hasInvite)
        }
    }
}

/// Post-signup confirmation matching the approved mockup (`D('made', ...)`):
/// offers optional two-factor setup and resets navigation so Back cannot resubmit signup.
struct YoureInView: View {
    let model: AccountModel
    let onStart: () -> Void
    @State private var settingUpTwoFactor = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Space.s4) {
                Image(systemName: "checkmark")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(width: Space.s8, height: Space.s8)
                    .background(theme.chip.color, in: Circle())
                    .accessibilityHidden(true)
                Text("You’re in")
                    .font(Typeface.display)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(model.backup?.isKeyHere == true
                     ? "Your recovery key is saved on this iPhone. You’ll need it for a new phone or a forgotten password."
                     : "Check Recovery key in Account before switching phones. You’ll also need it if you forget your password.")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if model.twoFactor != nil {
                    HeaderPill("Set up two-factor", isProminent: true, expands: true) {
                        settingUpTwoFactor = true
                    }
                    HeaderPill("Not now", expands: true, action: onStart)
                } else {
                    HeaderPill("Start", isProminent: true, expands: true, action: onStart)
                }
            }
            .padding(Space.s5)
            .itemCard()
            .padding(Space.s4)
            .frame(maxWidth: Metric.formWidth)
            .frame(maxWidth: .infinity)
        }
        .background(Backdrop().ignoresSafeArea())
        .navigationDestination(isPresented: $settingUpTwoFactor) {
            if let twoFactor = model.twoFactor {
                TwoFactorScreen(model: twoFactor)
            }
        }
        .onChange(of: settingUpTwoFactor) { _, showing in
            if !showing, case .on = model.twoFactor?.phase {
                onStart()
            }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }
}
