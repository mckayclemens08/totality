import SwiftUI
import TotalityUI

/// Sign in, or create an account, with a username and password. The full-screen sign-in page and the
/// Account sheet both use it. The password lives only in this view's state while it's typed, goes only to
/// the account server through `AccountModel`, and is cleared as soon as the account changes or the form
/// leaves the screen (non-negotiable 3).
struct SignInForm: View {
    let model: AccountModel
    @Binding var creating: Bool
    @State private var username = ""
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Metric.tileGap) {
            heading
                .padding(.bottom, Space.s6)
            formCard
            if let notice = model.notice {
                Text(notice)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(SignInForm.noticeID)
            }
            Text("Your password goes only to Totality's account server, over an encrypted connection, and is never kept on this device.")
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Space.s1)
        }
        .frame(maxWidth: Metric.formWidth)
        .onSubmit(submit)
        .onChange(of: model.phase) { forgetPasswords() }
        .onDisappear(perform: forgetPasswords)
    }

    static let noticeID = "notice"

    private var heading: some View {
        let theme = Theme.current
        return VStack(spacing: Space.s2) {
            Text(creating ? "Create account" : "Totality")
                .font(Typeface.hero)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text(creating
                 ? "Choose a username and a password of at least \(AccountModel.minimumPasswordLength) characters."
                 : "Everything, in one place.")
                .font(Typeface.tileRow)
                .foregroundStyle(theme.textSecondary.color)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var formCard: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            usernameField
            passwordField("Password", text: $password)
            if creating {
                passwordField("Confirm password", text: $confirmation)
                Text("Keep your password somewhere safe. You can't reset it here if you forget it. Your username can't be changed later.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            primaryButton
            Button {
                withMotion(Motion.snappy) { creating.toggle() }
                confirmation = ""
                model.notice = nil
            } label: {
                Text(creating ? "Back to sign in" : "Create an account")
                    .font(Typeface.caption)
                    .underline()
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, Space.s2)
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }

    private var primaryButton: some View {
        let theme = Theme.current
        let title = creating ? "Create account" : "Sign in"
        return Button(action: submit) {
            HStack(spacing: Space.s2) {
                if model.isWorking {
                    ProgressView()
                        .tint(theme.accentOn.color)
                        .accessibilityHidden(true)
                }
                Text(model.isWorking ? "Please wait…" : title)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Typeface.callout)
            .foregroundStyle(theme.accentOn.color)
            .padding(.vertical, Space.s2)
            .padding(.horizontal, Space.s4)
            .frame(maxWidth: .infinity, minHeight: Space.s7)
            .background(theme.accent.color, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .disabled(model.isWorking)
    }

    private var usernameField: some View {
        TextField("Username", text: $username, prompt: placeholder("Username"))
            .font(Typeface.tileRow)
            .foregroundStyle(Theme.current.textPrimary.color)
            .autocorrectionDisabled()
            // At sign-up iOS would offer an email address or Hide My Email, and neither is a username.
            .textContentType(creating ? nil : .username)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .raisedField()
    }

    private func passwordField(_ prompt: String, text: Binding<String>) -> some View {
        SecureField(prompt, text: text, prompt: placeholder(prompt))
            .font(Typeface.tileRow)
            .foregroundStyle(Theme.current.textPrimary.color)
            #if os(iOS)
            // iOS's strong-password fill needs Associated Domains, which the free Apple plan can't
            // have. On a sign-up form it would cover these fields and drop what's typed, even with
            // .password set, and .oneTimeCode is what keeps it away.
            .textContentType(creating ? .oneTimeCode : .password)
            #else
            .textContentType(.password)
            #endif
            .raisedField()
    }

    private func forgetPasswords() {
        password = ""
        confirmation = ""
    }

    private func submit() {
        guard !model.isWorking else { return }
        Task {
            if creating {
                await model.signUp(username: username, password: password, confirmation: confirmation)
            } else {
                await model.signIn(username: username, password: password)
            }
        }
    }
}

/// The page a device opens to before anyone has signed in on it, or after signing out (owner,
/// 2026-11-25). Once someone signs in here, the app opens straight to Home from then on.
public struct SignInPage: View {
    private let model: AccountModel
    @State private var creating = false

    public init(model: AccountModel) {
        self.model = model
    }

    public var body: some View {
        if model.signInStep == .password {
            form
        } else {
            SignInSecondStep(model: model)
                .tint(Theme.current.accent.color)
        }
    }

    private var form: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: Space.s5)
                        SignInForm(model: model, creating: $creating)
                        Spacer(minLength: Space.s5)
                    }
                    .padding(.horizontal, Space.s4 + Space.s1)
                    .padding(.bottom, Space.s6)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                #endif
                .onChange(of: model.notice) {
                    guard model.notice != nil else { return }
                    withMotion(Motion.snappy) { proxy.scrollTo(SignInForm.noticeID, anchor: .bottom) }
                }
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .tint(Theme.current.accent.color)
    }
}
