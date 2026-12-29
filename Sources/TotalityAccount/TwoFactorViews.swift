import SwiftUI
import TotalityUI
#if os(iOS)
import UIKit
#endif

/// Two-factor, from Account (mockup approved 2026-12-23). One page that moves through its steps.
struct TwoFactorScreen: View {
    let model: TwoFactorModel
    var startsMove = false
    #if DEBUG
    var isCapture = false
    #endif
    @State private var opened = false
    @Environment(\.dismiss) private var dismiss
    @State private var makingKey = false
    @State private var setupCode = ""
    @State private var typedKey = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                content
                if let notice = model.notice, !showsCode {
                    ProblemText(notice)
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .safeAreaInset(edge: .bottom) {
            if case .scan(let setup) = model.step {
                AccountButton(title: model.setupActionTitle, isWorking: model.isWorking) {
                    let typed = setupCode
                    setupCode = ""
                    Task { await model.submitSetupCode(typed, for: setup) }
                }
                .disabled(TwoFactorModel.code(setupCode) == nil)
                .padding(Space.s4)
            } else if let next {
                AccountButton(title: next.title, isWorking: model.isWorking, action: next.action)
                    .padding(Space.s4)
            }
        }
        .background(Backdrop())
        .sheetHeader("Two-factor", close: "Back", isCloseDisabled: model.isWorking, onClose: back)
        .edgeSwipeBack(swipeBack)
        .navigationDestination(isPresented: $makingKey) { BackupView(model: model.backup) }
        .task {
            guard !opened else { return }
            await model.openFromAccount(startsMove: startsMove)
            if !Task.isCancelled { opened = true }
        }
        .onChange(of: makingKey) {
            guard !makingKey, model.step == .makeRecoveryKey, case .ready = model.backup.phase else { return }
            Task { await model.turnOn() }
        }
        .onChange(of: model.step) { typedKey = ""; setupCode = "" }
        .sheet(isPresented: Binding(
            get: { model.step == .currentCode(.turnOff) },
            set: { visible in
                if !visible, !model.isWorking, model.step == .currentCode(.turnOff) { _ = model.back() }
            }
        )) {
            TurnOffSheet(model: model)
                .presentationDetents([.medium, .large])
                .interactiveDismissDisabled(model.isWorking)
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            Task { await model.setupKeyWasCaptured() }
        }
        #endif
    }

    private var swipeBack: (() -> Void)? {
        if model.isWorking { nil } else { { back() } }
    }

    private func back() {
        if !model.back() { dismiss() }
    }

    private var showsCode: Bool {
        switch model.step {
        case .newCode, .currentCode: true
        default: false
        }
    }

    private var next: (title: String, action: () -> Void)? {
        switch model.step {
        case .status where model.phase == .off: ("Turn on", { Task { await model.turnOn() } })
        case .enterRecoveryKey:
            ("Next", {
                let typed = typedKey
                typedKey = ""
                Task { await model.enterRecoveryKey(typed) }
            })
        default: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .status: status
        case .makeRecoveryKey: makeRecoveryKey
        case .enterRecoveryKey:
            RecoveryKeyField(typed: $typedKey)
            SmallText("It gets you back in if you lose your codes. Totality’s servers never receive the key itself.")
        case .scan(let setup): scan(setup)
        case .newCode:
            CodeEntry(text: "Enter the 6-digit code your code app shows for Totality.", notice: model.notice, isWorking: model.isWorking) {
                model.notice = nil
            } submit: { code in Task { await model.confirm(code) } }
        case .currentCode(.turnOff): status
        case .currentCode(let purpose):
            CodeEntry(
                text: codeText(purpose),
                notice: model.notice, isWorking: model.isWorking
            ) {
                model.notice = nil
            } submit: { code in Task { await model.enterCurrentCode(code) } }
        }
    }

    private func codeText(_ purpose: TwoFactorModel.Purpose) -> String {
        switch purpose {
        case .turnOff: "Enter the newest code to turn two-factor off."
        case .move: "Enter the newest code from the app you use now."
        case .confirmRecoveryKey: "Enter the newest code from your newest app to confirm your recovery key."
        }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .loading:
            LoadingCard("Two-factor", status: "Loading")
        case .failed:
            StepCard("Couldn’t reach Totality", detail: "Two-factor is unchanged", systemImage: "exclamationmark.triangle", tint: Theme.current.danger.color) {
                HeaderPill("Try again", isProminent: true, expands: true) { Task { await model.tryAgain() } }
            }
        case .off:
            StepCard("Off", systemImage: "lock")
            SmallText("Signing in on a new phone or browser will ask for your password and a 6-digit code. If you lose your codes, your recovery key gets you back in.")
            SmallText("Turning it on signs out your other phones and browsers.")
        case .on(let since):
            StepCard(
                "On",
                detail: model.requiredBy.map(TwoFactorScreen.needed) ?? "Since \(since.formatted(date: .long, time: .omitted))",
                systemImage: "checkmark", tint: Theme.current.success.color
            )
            if !model.recoveryReady {
                StepCard("Confirm your recovery key", detail: "Until you do, losing your codes would lock you out", systemImage: "key") {
                    HeaderPill("Confirm", isProminent: true, expands: true) { Task { await model.confirmRecoveryKey() } }
                }
            }
            GlassGroup {
                Button { Task { await model.move() } } label: { SettingsRow("Move to another code app") }
                NavigationLink { BackupView(model: model.backup) } label: {
                    SettingsRow("Recovery key", value: AccountPage.recoveryValue(model.backup))
                }
            }
            .buttonStyle(.plain)
            if model.requiredBy == nil {
                HeaderPill("Turn off", expands: true, isDestructive: true) { model.ask(for: .turnOff) }
            }
        }
    }

    static func needed(for group: String) -> String { "Needed while you manage \(group), a public group" }

    /// An account can have a recovery key this device hasn't been given yet.
    private var hasRecoveryKey: Bool {
        switch model.backup.phase {
        case .notSetUp: false
        default: true
        }
    }

    private var makeRecoveryKey: some View {
        let has = hasRecoveryKey
        return StepCard(
            has ? "Enter your recovery key first" : "Make a recovery key first",
            detail: "Without one, losing your codes would lock you out", systemImage: "key"
        ) {
            HeaderPill(has ? "Enter recovery key" : "Make recovery key", isProminent: true, expands: true) { makingKey = true }
        }
    }

    @ViewBuilder private func scan(_ setup: TwoFactorSetup) -> some View {
        VStack(spacing: Space.s4) {
            if let link = setup.link {
                ProfileQRCode(url: link, label: "QR code for your authenticator app")
                    .frame(maxWidth: Space.s8 * 3)
            }
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(setup.groupedKey)
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Setup key")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HeaderButton("Copy setup key for 2 minutes", systemImage: "doc.on.doc") {
                    #if DEBUG
                    guard !isCapture else { return }
                    #endif
                    if !RecoveryKeyClipboard.copy(setup.key) { model.notice = "Couldn’t copy the setup key." }
                }
            }
        }
        .hiddenFromPictures()
        .itemCard()
        SmallText("Anyone with this key can make your codes.")
        #if os(iOS)
        HeaderPill("Add to Passwords", systemImage: "key", isProminent: true, expands: true) {
            // The system's own opener: this link holds the key, so it never goes through the app's link handling.
            #if DEBUG
            guard !isCapture else { return }
            #endif
            if let link = setup.passwordsLink { UIApplication.shared.open(link) }
        }
        #endif
        SmallText("Code it shows")
        VerificationField(code: $setupCode, prompt: "6 digits", modelBusy: model.isWorking) { model.notice = nil }
    }
}

private struct VerificationField: View {
    @Binding var code: String
    let prompt: String
    let modelBusy: Bool
    let edited: () -> Void

    var body: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "key").accessibilityHidden(true)
            TextField(prompt, text: Binding(get: { code }, set: { value in
                code = CodeEntry.next(after: code, typed: value)
                edited()
            }))
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            #endif
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .font(Typeface.body)
        .raisedField()
        .hiddenFromPictures()
        .disabled(modelBusy)
    }
}

private struct TurnOffSheet: View {
    let model: TwoFactorModel
    @State private var code = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s4) {
                    SmallText("Anyone with your password could sign in.")
                    VerificationField(code: $code, prompt: "Code", modelBusy: model.isWorking) { model.notice = nil }
                    if let notice = model.notice { ProblemText(notice) }
                    HeaderPill(model.isWorking ? "Turning off…" : "Turn off", expands: true, isDestructive: true) {
                        let typed = code
                        code = ""
                        Task { await model.enterCurrentCode(typed) }
                    }
                    .disabled(model.isWorking || TwoFactorModel.code(code) == nil || model.requiredBy != nil)
                    HeaderPill("Keep it on", expands: true) { _ = model.back() }
                        .disabled(model.isWorking)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Turn off two-factor?", isCloseDisabled: model.isWorking) { _ = model.back() }
        }
    }
}

/// The card on the Account page while two-factor is off.
struct TwoFactorPrompt: View {
    let model: TwoFactorModel
    let setUp: () -> Void

    var body: some View {
        StepCard(
            "Add a second step",
            detail: model.requiredBy.map(TwoFactorScreen.needed) ?? "A code from your phone when you sign in somewhere new",
            systemImage: "lock"
        ) {
            HStack(spacing: Space.s2) {
                HeaderPill("Set up", isProminent: true, expands: true, action: setUp)
                if model.requiredBy == nil {
                    HeaderPill("Not now", expands: true) { model.hidePrompt() }
                }
            }
        }
    }
}

/// The rest of signing in once the password was right: a code, or the recovery key.
struct SignInSecondStep: View {
    let model: AccountModel
    @State private var typedKey = ""
    @State private var code = ""

    var body: some View {
        let isKey = model.signInStep == .recoveryKey
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                if isKey {
                    RecoveryKeyField(typed: $typedKey)
                    SmallText("Two-factor turns off so you can set it up again. Totality’s servers never receive the key itself.")
                    if let notice = model.notice { ProblemText(notice) }
                } else {
                    SmallText("Six digits from your code app.")
                    VerificationField(code: $code, prompt: "Code", modelBusy: model.isWorking) { model.notice = nil }
                    if let notice = model.notice { ProblemText(notice) }
                }
            }
            .frame(maxWidth: Metric.formWidth)
            .padding(Space.s4)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            if isKey {
                AccountButton(title: "Sign in", isWorking: model.isWorking) {
                    let typed = typedKey
                    typedKey = ""
                    Task { await model.signIn(recoveryKey: typed) }
                }
                .frame(maxWidth: Metric.formWidth)
                .padding(Space.s4)
            } else {
                VStack(spacing: Space.s3) {
                    AccountButton(title: "Continue", isWorking: model.isWorking) {
                        let typed = code
                        code = ""
                        Task { await model.enterCode(typed) }
                    }
                    .disabled(TwoFactorModel.code(code) == nil)
                    HeaderPill("Use my recovery key", expands: true) { model.useRecoveryKey() }
                        .disabled(model.isWorking)
                }
                .frame(maxWidth: Metric.formWidth)
                .padding(Space.s4)
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .sheetHeader(isKey ? "Recovery key" : "Your code", close: "Back", isCloseDisabled: model.isWorking) { model.signInBack() }
        .onChange(of: model.signInStep) { typedKey = ""; code = "" }
    }
}

/// Six boxes over one field, so pasting and iOS's code suggestions fill them all. The sixth digit sends it.
private struct CodeEntry: View {
    let text: String
    let notice: String?
    let isWorking: Bool
    let edited: () -> Void
    let submit: (String) -> Void
    @State private var code = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s4) {
            Text(text)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s2) {
                ForEach(0..<6, id: \.self) { box($0) }
            }
            .hiddenFromPictures()
            .accessibilityHidden(true)
            .overlay { field }
            if isWorking {
                ProgressView().accessibilityLabel("Checking the code")
            } else if let notice {
                ProblemText(notice)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .onAppear { isFocused = true }
        .onDisappear { code = "" }
    }

    private var field: some View {
        TextField("", text: Binding(get: { code }, set: type), prompt: Text(""))
            .textFieldStyle(.plain)
            .foregroundStyle(.clear)
            .tint(.clear)
            .accessibilityLabel("6-digit code")
            .focused($isFocused)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            #endif
    }

    private func type(_ typed: String) {
        guard !isWorking else { return }
        let next = Self.next(after: code, typed: typed)
        guard next != code else { return }
        code = next
        edited()
        if next.count == 6 { submit(next) }
    }

    /// A digit typed after six starts a new code, as after a wrong one.
    static func next(after code: String, typed: String) -> String {
        let digits = TwoFactorModel.digits(in: typed)
        let isNew = code.count == 6 && digits.count > 6 && digits.hasPrefix(code)
        return String((isNew ? digits.dropFirst(6) : digits[...]).prefix(6))
    }

    private func box(_ index: Int) -> some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        let digit = index < code.count ? String(code[code.index(code.startIndex, offsetBy: index)]) : ""
        return Text(digit)
            .font(Typeface.headline)
            .foregroundStyle(theme.textPrimary.color)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: Space.s7, minHeight: Space.s7)
            .neumorphic(.raised, in: shape)
            .overlay {
                if notice != nil, !isWorking { shape.stroke(theme.danger.color, lineWidth: Space.hairline) }
            }
    }
}
