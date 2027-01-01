import SwiftUI
import TotalityCore
import TotalityUI

/// The recovery key: where it's kept, seeing and copying it, and typing it on a device that doesn't have it. The
/// warning is deliberately blunt: losing it is the one thing in the app that can't be undone by anyone.
struct BackupView: View {
    let model: BackupModel
    var twoFactor: TwoFactorModel? = nil
    var isSheet = false
    var onClose: (() -> Void)? = nil
    @State private var typed = ""
    @State private var shown: RecoveryKey?
    @State private var problem: String?
    @State private var confirmation: String?
    @State private var copied = false
    @State private var isSaving = false
    @State private var checkingCopy = false
    @State private var copyToCheck = ""
    @State private var copyCheckResult: String?
    @State private var confirmingReplace = false
    @State private var askingReplaceCode = false
    @State private var replaceCode = ""
    @State private var replaceCodeError: String?
    @State private var sharing: Shared?
    @Environment(\.scenePhase) private var scenePhase

    private struct Shared: Identifiable {
        let id = UUID()
        let key: String
    }

    /// How long a key stays on screen.
    private static let shownFor = Duration.seconds(120)
    static let warning = "If you lose your recovery key and all your devices, your content is gone. Nobody can get it back, including you."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                content
                if let confirmation {
                    Text(confirmation)
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.success.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = problem ?? model.notice { ProblemText(notice) }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if canShow && (shown != nil || model.phase == .notSetUp) {
                actions
                    .padding(Space.s4)
            }
        }
        .background(Backdrop())
        .modifier(BackupHeader(isSheet: isSheet, isDisabled: model.phase == .working, onClose: onClose))
        .interactiveDismissDisabled(model.phase == .working)
        .task { await model.openRecoverySheet() }
        .onChange(of: model.phase) { typed = ""; problem = nil; hide() }
        .onDisappear(perform: hide)
        // Seeing it again takes Face ID again.
        .onChange(of: scenePhase) { if scenePhase == .background { hide() } }
        .task(id: shown?.encoded) {
            guard shown != nil, (try? await Task.sleep(for: Self.shownFor)) != nil else { return }
            hide()
        }
        #if os(iOS)
        .sheet(item: $sharing) { shared in
            SystemShareSheet(items: [shared.key], onDone: { sharing = nil }, onShared: { model.settleCopy() })
        }
        #endif
        .confirmationDialog("Make a new recovery key?", isPresented: $confirmingReplace, titleVisibility: .visible) {
            Button("Make a new one", role: .destructive) { Task { await startReplace() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your old recovery key won’t open a new phone or reset your password once it’s replaced. Save a copy of the new one.")
        }
        .sheet(isPresented: $askingReplaceCode) {
            replaceCodeSheet
        }
    }

    private var replaceCodeSheet: some View {
        let working = model.phase == .working
        return NavigationStack {
            VStack(alignment: .leading, spacing: Space.s4) {
                SmallText("Enter a new 6-digit code from your authenticator app to finish replacing your recovery key.")
                VerificationField(code: $replaceCode, prompt: "Code", modelBusy: working) {
                    replaceCodeError = nil
                }
                if let replaceCodeError { ProblemText(replaceCodeError) }
                HeaderPill(working ? "Replacing…" : "Replace recovery key", isProminent: true, expands: true) {
                    let code = replaceCode
                    replaceCode = ""
                    Task { await submitReplace(code: code) }
                }
                .disabled(working || TwoFactorModel.code(replaceCode) == nil)
                HeaderPill("Cancel", expands: true) {
                    replaceCode = ""
                    replaceCodeError = nil
                    askingReplaceCode = false
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s4)
            .background(Backdrop())
            .sheetHeader("Enter code", isCloseDisabled: working) {
                replaceCode = ""
                replaceCodeError = nil
                askingReplaceCode = false
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(working)
    }

    private func startReplace() async {
        confirmation = nil
        problem = nil
        let answer = await OwnerCheck.ask("Make a new recovery key")
        problem = answer.problem
        guard answer == .passed, scenePhase == .active, model.canUseRecoveryCopy else { return }
        await applyReplaceResult(await model.replaceKey())
    }

    private func submitReplace(code: String) async {
        guard let twoFactor else {
            replaceCodeError = AccountError.freshCodeNeeded.message
            return
        }
        let result = await model.replaceKey(twoFactorCode: code) { try await twoFactor.proveFreshCode($0) }
        if case .failed(let message) = result {
            replaceCodeError = message
            return
        }
        askingReplaceCode = false
        replaceCodeError = nil
        await applyReplaceResult(result)
    }

    private func applyReplaceResult(_ result: BackupModel.ReplaceResult) async {
        switch result {
        case .replaced(let matrixUpdated):
            hide()
            problem = nil
            confirmation = matrixUpdated ? "Your recovery key was replaced. Save a copy of the new one." : nil
        case .needsCode:
            replaceCode = ""
            replaceCodeError = nil
            askingReplaceCode = true
        case .failed(let message):
            problem = message
        }
    }

    private func show() async {
        let answer = await OwnerCheck.ask("Show your recovery key")
        problem = answer.problem
        guard answer == .passed, scenePhase == .active, canShow else { return }
        let key = await model.savedKey()
        guard scenePhase == .active, canShow else { return }
        shown = key
        if key == nil { problem = "Couldn’t open the saved key. Try again." }
    }

    private func keep() async {
        isSaving = true
        defer { isSaving = false }
        switch await model.keepTyped(typed) {
        case nil: problem = AccountError.wrongRecoveryKey.message
        case false?: problem = "That’s your key, but it couldn’t be saved on this iPhone."
        case true?:
            problem = nil
            typed = ""
        }
    }

    private func hide() {
        checkingCopy = false
        copyToCheck = ""
        copyCheckResult = nil
        shown = nil
        copied = false
    }

    /// Kept here, whether or not a server has its copy of what it opens yet.
    private var canShow: Bool {
        switch model.phase {
        case .checking, .ready: model.canUseRecoveryCopy
        case .notSetUp: model.isKeyHere
        default: false
        }
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing: Space.s3) {
            if let shown {
                HeaderPill("Save a copy", systemImage: "square.and.arrow.up", isProminent: true, expands: true) {
                    sharing = Shared(key: shown.encoded)
                }
                HeaderPill(copied ? "Copied for 2 minutes" : "Copy for 2 minutes", systemImage: copied ? "checkmark" : "doc.on.doc", expands: true) {
                    copied = RecoveryKeyClipboard.copy(shown.encoded)
                    problem = copied ? nil : "Couldn’t copy your recovery key securely."
                    if copied { model.settleCopy() }
                }
            } else {
                HeaderPill("Show key", systemImage: "eye", isProminent: true, expands: true) {
                    Task { await show() }
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .checking:
            readyLocalKeyView
        case .working:
            LoadingCard("Recovery key", status: "Working. Keep Totality open.")
        case .unavailable:
            StepCard("Couldn’t reach Totality", detail: "Your recovery key is unchanged", systemImage: "exclamationmark.triangle") {
                HeaderPill("Try again", isProminent: true, expands: true) { Task { await model.load() } }
            }
        case .notSetUp:
            if model.isKeyHere {
                StepCard("Your key isn’t backed up yet", detail: "Totality keeps trying. Save a copy now.", systemImage: "exclamationmark.triangle", tint: Theme.current.danger.color)
                keyCard
            } else if model.isBackupMissing {
                StepCard("Your backup is missing", detail: "Open Totality on a device that already has your things. It puts the backup back.", systemImage: "exclamationmark.triangle", tint: Theme.current.danger.color) {
                    HeaderPill("Check again", isProminent: true, expands: true) { Task { await model.load() } }
                }
            } else {
                StepCard("No recovery key", detail: "Your things stay on this device until you have one", systemImage: "key") {
                    HeaderPill("Make recovery key", isProminent: true, expands: true) { Task { await model.makeKey() } }
                }
            }
            warning
            releaseButton
        case .needsKey:
            AccountDetail(text: NeedsKeyPage.what)
            RecoveryKeyField(typed: $typed, isBad: model.notice != nil)
            AccountButton(title: "Continue", isWorking: false) { Task { await model.enter(typed) } }
            warning
            releaseButton
        case .confirmingOwnership:
            AccountDetail(text: "This device already has encrypted content on it. Is it yours?")
            AccountDetail(text: "Yes moves it into your account. If it's someone else's, say no and sign in with their account instead.")
            AccountButton(title: "Yes, it's mine", isWorking: false) {
                Task {
                    let answer = await OwnerCheck.ask("Move what’s on this device into your account")
                    problem = answer.problem
                    if answer == .passed { await model.confirmOwnership() }
                }
            }
            HeaderPill("No, it isn't", expands: true) { model.declineOwnership() }
        case .otherAccount:
            AccountDetail(text: "The encrypted content on this device belongs to a different account, so a recovery key can't be set up here. Sign in with that account to manage it.")
            if model.canProveOwnership {
                AccountDetail(text: "If it's yours, enter this account's recovery key to prove it.")
                RecoveryKeyField(typed: $typed)
                AccountButton(title: "It's mine", isWorking: false) { Task { await model.proveOwnership(typed) } }
            }
        case .ready(let copies):
            if model.isKeyHere {
                readyLocalKeyView
                if model.canResetPassword == false {
                    ProblemText("This key can’t replace a forgotten password right now. Changing your password fixes that.")
                }
            } else {
                StepCard("Not on this iPhone", detail: "Only you have it. Enter it to keep it here too.", systemImage: "key") {
                    RecoveryKeyField(typed: $typed)
                    HeaderPill(isSaving ? "Saving…" : "Save on this iPhone", isProminent: true, expands: true) { Task { await keep() } }
                        .disabled(typed.isEmpty || isSaving)
                }
            }
            if !copies.matrix, !copies.supabase {
                HeaderPill("Try the backup again", expands: true) { Task { await model.load() } }
            }
        }
    }

    private var recoveryExplanation: String {
        guard model.canUseRecoveryCopy else { return "Checking whether your recovery key is saved on this iPhone…" }
        if model.canResetPassword == true {
            return "It opens your messages and files on a new phone, and resets a forgotten password. Saved in this iPhone’s passwords."
        }
        return "It opens your messages and files on a new phone. Saved in this iPhone’s passwords."
    }

    /// Approved `reckey-light.jpg`: masked dots card, plain explanation, and 4 action rows.
    private var readyLocalKeyView: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            VStack(spacing: Space.s2) {
                if let shown {
                    Text(shown.encoded)
                        .font(Typeface.code)
                        .foregroundStyle(theme.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .hiddenFromPictures(when: true)
                        .accessibilityLabel(shown.encoded)
                } else {
                    Text("•••• •••• ••••\n•••• •••• ••••")
                        .font(Typeface.code.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .lineSpacing(Space.s2)
                        .accessibilityLabel("Hidden")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.s5)
            .itemCard()

            Text(recoveryExplanation)
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            GlassGroup {
                Button { Task { await show() } } label: {
                    SettingsRow("Show with Face ID", value: nil, systemImage: "eye", hasChevron: false)
                }
                .buttonStyle(.plain)

                Button {
                    checkingCopy.toggle()
                    copyToCheck = ""
                    copyCheckResult = nil
                } label: {
                    SettingsRow("Check a copy", value: nil, systemImage: "checkmark", hasChevron: false)
                }
                .buttonStyle(.plain)
                if checkingCopy {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        RecoveryKeyField(typed: $copyToCheck)
                            .onChange(of: copyToCheck) { copyCheckResult = nil }
                        HeaderPill("Check", isProminent: true, expands: true) {
                            copyCheckResult = model.matchesSavedCopy(copyToCheck)
                                ? "Matches your recovery key."
                                : AccountError.wrongRecoveryKey.message
                        }
                        .disabled(copyToCheck.isEmpty)
                        if let copyCheckResult {
                            Text(copyCheckResult)
                                .font(Typeface.caption)
                                .foregroundStyle(copyCheckResult.hasPrefix("Matches") ? theme.success.color : theme.danger.color)
                        }
                    }
                    .padding(.bottom, Space.s2)
                }

                Button {
                    if let shown {
                        sharing = Shared(key: shown.encoded)
                    } else {
                        Task {
                            await show()
                            if let shown { sharing = Shared(key: shown.encoded) }
                        }
                    }
                } label: {
                    SettingsRow("Save another copy", value: nil, systemImage: "square.and.arrow.up", hasChevron: true)
                }
                .buttonStyle(.plain)

                Button {
                    confirmingReplace = true
                } label: {
                    SettingsRow("Make a new one", value: nil, systemImage: "arrow.triangle.2.circlepath", hasChevron: false)
                }
                .buttonStyle(.plain)
            }
            .disabled(!model.canUseRecoveryCopy)
        }
    }

    private var keyCard: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            SectionLabel("Recovery key", sentenceCase: true)
            Text(shown?.encoded ?? "•••• •••• •••• •••• •••• ••••")
                .font(Typeface.code)
                .foregroundStyle(Theme.current.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .hiddenFromPictures(when: shown != nil)
                .accessibilityLabel(shown?.encoded ?? "Hidden")
        }
        .itemCard()
    }

    @ViewBuilder private var releaseButton: some View {
        if model.canRelease {
            HeaderPill("This content isn't mine", expands: true) { Task { await model.release() } }
        }
    }

    private var warning: some View {
        Text(Self.warning)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.danger.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct BackupHeader: ViewModifier {
    let isSheet: Bool
    let isDisabled: Bool
    let onClose: (() -> Void)?

    func body(content: Content) -> some View {
        if isSheet {
            content.sheetHeader("Recovery key", isCloseDisabled: isDisabled, onClose: { onClose?() })
        } else {
            content.pushedHeader("Recovery key", isBackDisabled: isDisabled)
        }
    }
}

/// After signing in on a device that has no recovery key for the account (approved mockup, 2026-12-25).
public struct NeedsKeyPage: View {
    static let what = "It opens your notes, files, mail and past messages on this iPhone."

    private let model: BackupModel
    private let onDone: () -> Void
    @State private var typed = ""

    public init(model: BackupModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        let isWorking = [.working, .checking].contains(model.phase)
        AuthPage(title: "Recovery key", back: nil) {
            AccountDetail(text: Self.what)
            VStack(alignment: .leading, spacing: Space.s3) {
                RecoveryKeyField(typed: $typed, isBad: model.notice != nil)
                if let notice = model.phase == .unavailable ? "Couldn’t reach Totality." : model.notice {
                    ProblemText(notice)
                        .padding(.horizontal, Space.s4)
                }
            }
            .disabled(isWorking)
            HeaderPill(isWorking ? "Opening your things…" : model.phase == .unavailable ? "Try again" : "Continue", isProminent: true, expands: true) {
                Task { await enter() }
            }
            .allowsHitTesting(!isWorking)
            HeaderPill("Not now", expands: true, action: onDone)
                .disabled(isWorking)
            SmallText("Until then they stay locked here. Groups, new messages and Social still work.")
        }
        .onSubmit { Task { await enter() } }
        .onDisappear { typed = "" }
        // iCloud Keychain can bring the key while this is up.
        .onChange(of: model.phase, initial: true) {
            switch model.phase {
            case .needsKey, .checking, .working, .unavailable: break
            // Joined by itself, or a question only Account can ask.
            case .ready, .notSetUp, .confirmingOwnership, .otherAccount: onDone()
            }
        }
    }

    private func enter() async {
        // What was typed stays while the backup is looked for again.
        if model.phase == .unavailable { await model.load() }
        guard model.phase == .needsKey, !typed.isEmpty else { return }
        await model.enter(typed)
    }
}
