import SwiftUI
import TotalityUI
#if os(iOS)
import UIKit
#endif

/// Two-factor, from Account (mockup approved 2026-12-23). One page that moves through its steps.
struct TwoFactorScreen: View {
    let model: TwoFactorModel
    @Environment(\.dismiss) private var dismiss
    @State private var makingKey = false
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
            if let next {
                AccountButton(title: next.title, isWorking: model.isWorking, action: next.action)
                    .padding(Space.s4)
            }
        }
        .background(Backdrop())
        .sheetHeader("Two-factor", close: "Back", isCloseDisabled: model.isWorking, onClose: back)
        .edgeSwipeBack(model.isWorking ? nil : back)
        .navigationDestination(isPresented: $makingKey) { BackupView(model: model.backup) }
        .task { await model.load() }
        .onChange(of: makingKey) {
            guard !makingKey, model.step == .makeRecoveryKey, case .ready = model.backup.phase else { return }
            Task { await model.turnOn() }
        }
        .onChange(of: model.step) { typedKey = "" }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            Task { await model.setupKeyWasCaptured() }
        }
        #endif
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
        case .scan: ("Next", { model.next() })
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
            SmallText("It gets you back in if you lose your codes. The key itself never leaves this iPhone.")
        case .scan(let setup): scan(setup)
        case .newCode:
            CodeEntry(text: "Enter the code Passwords shows for Totality.", notice: model.notice, isWorking: model.isWorking) {
                model.notice = nil
            } submit: { code in Task { await model.confirm(code) } }
        case .currentCode(let purpose):
            CodeEntry(
                text: purpose == .turnOff ? "Enter the newest code to turn two-factor off." : "Enter the newest code from the app you use now.",
                notice: model.notice, isWorking: model.isWorking
            ) {
                model.notice = nil
            } submit: { code in Task { await model.enterCurrentCode(code) } }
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
            GlassGroup {
                Button { model.ask(for: .move) } label: { SettingsRow("Move to another app") }
                NavigationLink { BackupView(model: model.backup) } label: {
                    SettingsRow("Recovery key", value: AccountPage.recoveryValue(model.backup.phase))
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
        case .notSetUp, .showingKey, .confirmingKey: false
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
        #if os(iOS)
        HeaderPill("Add to Passwords", systemImage: "key", isProminent: true, expands: true) {
            // The system's own opener: this link holds the key, so it never goes through the app's link handling.
            if let link = setup.passwordsLink { UIApplication.shared.open(link) }
        }
        #endif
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
                    if !RecoveryKeyClipboard.copy(setup.key) { model.notice = "Couldn’t copy the setup key." }
                }
            }
        }
        .hiddenFromPictures()
        .itemCard()
        SmallText("Anyone with this key can make your codes.")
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

    var body: some View {
        let isKey = model.signInStep == .recoveryKey
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                if isKey {
                    RecoveryKeyField(typed: $typedKey)
                    SmallText("Two-factor turns off so you can set it up again. The key itself never leaves this iPhone.")
                    if let notice = model.notice { ProblemText(notice) }
                } else {
                    CodeEntry(text: "Open Passwords, or the app that makes your codes.", notice: model.notice, isWorking: model.isWorking) {
                        model.notice = nil
                    } submit: { code in Task { await model.enterCode(code) } }
                    HeaderPill("Use recovery key", systemImage: "key", expands: true) { model.useRecoveryKey() }
                        .disabled(model.isWorking)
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
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .sheetHeader(isKey ? "Recovery key" : "Enter code", close: "Back", isCloseDisabled: model.isWorking) { model.signInBack() }
        .onChange(of: model.signInStep) { typedKey = "" }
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
        TextField("6-digit code", text: Binding(get: { code }, set: type))
            .textFieldStyle(.plain)
            .foregroundStyle(.clear)
            .tint(.clear)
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

private struct RecoveryKeyField: View {
    @Binding var typed: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Recovery key")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityHidden(true)
            TextField("Recovery key", text: $typed, axis: .vertical)
                .font(Typeface.code)
                .lineLimit(3, reservesSpace: true)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .hiddenFromPictures()
                .raisedField(.block)
        }
    }
}

private struct StepCard<Actions: View>: View {
    let title: String
    let detail: String?
    let systemImage: String
    let tint: Color?
    let actions: Actions

    init(_ title: String, detail: String? = nil, systemImage: String, tint: Color? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tint = tint
        self.actions = actions()
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage)
                    .font(Typeface.callout)
                    .foregroundStyle(tint ?? theme.textPrimary.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if Actions.self != EmptyView.self { actions }
        }
        .itemCard()
    }
}

extension StepCard where Actions == EmptyView {
    init(_ title: String, detail: String? = nil, systemImage: String, tint: Color? = nil) {
        self.init(title, detail: detail, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

private struct SmallText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.danger.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keys and codes fade while the app isn't in front or the screen is being recorded or mirrored, so they
/// aren't in the app switcher's picture or a recording.
private struct HiddenFromPictures: ViewModifier {
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isCaptured

    func body(content: Content) -> some View {
        content.opacity(scenePhase == .active && !isCaptured ? 1 : 0)
    }
    #else
    func body(content: Content) -> some View { content }
    #endif
}

private extension View {
    func hiddenFromPictures() -> some View { modifier(HiddenFromPictures()) }
}
