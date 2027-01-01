#if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
import AVFoundation
import CallKit
import Intents
import PushKit
import StoreKit
import TotalityContacts
import TotalityCore
import TotalityMessages
import UIKit
@preconcurrency import WebRTC

/// Rings voice calls through iOS, with Totality closed or the phone locked (docs/ringing-calls-design.md). It
/// takes Apple's call pushes, shows calls through CallKit and gives CallKit the audio. `VoiceCalls` makes the
/// calls themselves, and this only passes on what iOS and the person ask of them.
///
/// iOS ends an app that gets a call push and doesn't report a call at once, and stops sending them if it keeps
/// happening. So a push always goes through `CallRules.plan`, which always has a call to report.
@MainActor
final class CallRinger: NSObject {
    static let shared = CallRinger()

    private var calls: VoiceCalls { .shared }
    private var registry: PKPushRegistry?
    private var provider: CXProvider?
    private let controller = CXCallController()
    /// Calls iOS knows about and hasn't been told are over.
    private var live: Set<UUID> = []
    /// Answered here, and shown by iOS as connecting until the audio does.
    private var answering: [UUID: CXAnswerCallAction] = [:]
    /// The switches changed during a call, and wait for it to end.
    private var changesWaiting = false
    private var didConfigureManualAudio = false
    private var isSignedOut = false
    /// Started before the phone's first unlock, when whether calls ring here can't be read.
    private var startedLocked = false
    /// Each stands in for `provider` for one push that arrived with ringing off, only to report it and end it.
    private var reporters: [UUID: CXProvider] = [:]
    /// Tokens are given and taken back one at a time, so the push service hears it in order.
    private var tokenWork: Task<Void, Never>?

    private static let onKey = "calls.on", storeKey = "calls.store"

    /// Whether Apple allows CallKit here at all.
    private static var isAllowed: Bool {
        CallRules.allowsCallKit(storefront: UserDefaults.standard.string(forKey: storeKey), region: Locale.current.region?.identifier)
    }

    /// Whether calls ring here, as last decided with Totality open.
    private var mayRing: Bool {
        guard Self.isAllowed, !isSignedOut else { return false }
        return UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? startedLocked
    }

    // MARK: On and off

    /// As the app launches. Only a phone that asked for call pushes before gets one now. Before the first unlock
    /// that can't be read, and a push may be why the app is starting, so it gets ready either way.
    func launch() {
        CallSettings.shared.changed = { CallRinger.shared.settingsChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
        startedLocked = UserDefaults.standard.object(forKey: Self.onKey) == nil && !UIApplication.shared.isProtectedDataAvailable
        // Always there to report a push that was already on its way. Without a type it asks for none.
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        self.registry = registry
        if mayRing { turnOn() } else { registry.desiredPushTypes = [] }
    }

    /// Signed in with Totality open: rings if it may, and gives the push service this phone's call token again.
    func start() {
        isSignedOut = false
        Task {
            if let store = await Storefront.current?.countryCode { UserDefaults.standard.set(store, forKey: Self.storeKey) }
            guard !isSignedOut else { return }
            apply()
        }
    }

    private func apply() {
        guard calls.call == nil else {
            changesWaiting = true
            return
        }
        changesWaiting = false
        let allowed = Self.isAllowed
        CallSettings.shared.isAvailable = allowed
        if allowed, CallSettings.shared.ringsLikePhone, !isSignedOut {
            UserDefaults.standard.set(true, forKey: Self.onKey)
            turnOn()
            if let token = registry?.pushToken(for: .voIP) { register(token) }
        } else {
            Task {
                await turnOff()
                // One from an earlier time may still be waiting.
                guard let account = await AccountSetup.accountID?() else { return }
                await inOrder { await self.takeBackWaiting(for: account) }.value
            }
        }
    }

    private func settingsChanged() {
        provider?.configuration = Self.configuration()
        if AccountSetup.searchToken != nil, !isSignedOut { apply() }
    }

    private func turnOn() {
        if provider == nil {
            let provider = CXProvider(configuration: Self.configuration())
            provider.setDelegate(self, queue: nil)
            self.provider = provider
            calls.useCallKit(true)
        }
        registry?.desiredPushTypes = [.voIP]
    }

    /// Defers WebRTC audio-session initialization until Home has appeared or a CallKit call activates (HOME-17).
    func prepareAudioAfterHome() {
        guard provider != nil else { return }
        configureManualAudio()
    }

    private func configureManualAudio() {
        guard !didConfigureManualAudio else { return }
        didConfigureManualAudio = true
        // WebRTC leaves the audio alone until CallKit says it's this call's turn.
        RTCAudioSession.sharedInstance().useManualAudio = true
        RTCAudioSession.sharedInstance().isAudioEnabled = false
    }

    /// iOS turns the token off whatever the network is like, and Apple then tells the push service it's gone.
    /// The push service is also told here.
    private func turnOff() async {
        UserDefaults.standard.set(false, forKey: Self.onKey)
        startedLocked = false
        registry?.desiredPushTypes = []
        if let provider {
            calls.useCallKit(false)
            provider.invalidate()
            self.provider = nil
            live.removeAll()
            answering.removeAll()
            RTCAudioSession.sharedInstance().useManualAudio = false
        }
        await takeBack()
    }

    /// Before signing out, while the sign-in still works.
    func signedOut() async {
        isSignedOut = true
        changesWaiting = false
        await calls.watch(nil, chats: [], leaving: true)
        CallerBook.clear()
        if let account = SignedInAccount.shared.id { WaitingCalls.clear(account: account) }
        await turnOff()
        await MatrixMessagesService.closeOpenedForCall()
    }

    // MARK: The call token

    private func inOrder(_ job: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let before = tokenWork
        let work = Task {
            await before?.value
            await job()
        }
        tokenWork = work
        return work
    }

    private func register(_ new: Data) {
        _ = inOrder { await self.give(new) }
    }

    /// Gives the push service this phone's call token for whoever is signed in, under an ID made for them here.
    /// The ID is kept first, so no push can come back with one this phone doesn't know.
    private func give(_ new: Data) async {
        guard provider != nil, let signIn = AccountSetup.searchToken, let account = await AccountSetup.accountID?() else { return }
        if let old = CallRegistration.current(), old.account != account || old.token != new { forget(old) }
        let mine = CallRegistration.current() ?? CallRegistration(account: account, token: new)
        guard provider != nil, !isSignedOut, (try? mine.save()) != nil else { return }
        CallTokenRemovals.done(new, for: account)
        await takeBackWaiting(for: account)
        let isGiven = (try? await PushClient(token: signIn).registerCalls(
            device: new, registration: mine.id, sandbox: PushClient.isSandbox
        )) != nil
        // Turned off, signed out or another account by now: what was given is taken back.
        guard provider != nil, !isSignedOut, CallRegistration.current() == mine, await AccountSetup.accountID?() == account else {
            if CallRegistration.current() == mine { forget(mine) } else { CallTokenRemovals.add(mine) }
            await takeBackWaiting(for: account)
            return
        }
        if isGiven { SharedContainer.ringsCalls = true }
    }

    /// From here a push for this registration never rings, whether or not the push service hears about it.
    private func forget(_ old: CallRegistration) {
        SharedContainer.ringsCalls = false
        CallRegistration.clear()
        CallTokenRemovals.add(old)
    }

    private func takeBack() async {
        SharedContainer.ringsCalls = false
        guard let old = CallRegistration.current() else { return }
        forget(old)
        await inOrder { await self.takeBackWaiting(for: old.account) }.value
    }

    /// Tells the push service to forget the tokens this account has waiting. What fails is tried again the next
    /// time the account opens Totality.
    private func takeBackWaiting(for account: String) async {
        for old in CallTokenRemovals.due(for: account) {
            guard let signIn = AccountSetup.searchToken, await AccountSetup.accountID?() == account,
                  (try? await PushClient(token: signIn).removeCalls(device: old)) != nil else { return }
            CallTokenRemovals.done(old, for: account)
        }
    }

    // MARK: What VoiceCalls asks of iOS

    /// A call that came over the open chat rings the same way as one that came by push.
    func report(_ id: UUID, from chat: ChatSummary) {
        guard let provider else { return }
        live.insert(id)
        provider.reportNewIncomingCall(with: id, update: Self.update(name: chat.title, person: chat.otherPerson)) { @Sendable error in
            let failure = error.map(CallReportFailure.init)
            Task { @MainActor in CallRinger.shared.reported(id, failure) }
        }
    }

    private func reported(_ id: UUID, _ failure: CallReportFailure?) {
        // The push got there first, and that one is ringing.
        guard let failure, !failure.isRepeat else { return }
        live.remove(id)
        calls.notRung(id)
    }

    func rename(_ id: UUID, to chat: ChatSummary) {
        guard live.contains(id) else { return }
        provider?.reportCall(with: id, updated: Self.update(name: chat.title, person: chat.otherPerson))
    }

    /// Starts an outgoing call. False when iOS won't, such as with another call it can't hold.
    func start(_ id: UUID, to chat: ChatSummary) async -> Bool {
        let action = CXStartCallAction(call: id, handle: Self.handle(name: chat.title, person: chat.otherPerson))
        live.insert(id)
        guard await request(action), live.contains(id) else {
            live.remove(id)
            return false
        }
        provider?.reportCall(with: id, updated: Self.update(name: chat.title, person: chat.otherPerson))
        return true
    }

    func connected(_ id: UUID) {
        if let action = answering.removeValue(forKey: id) {
            action.fulfill()
        } else if live.contains(id), calls.call?.outgoing == true {
            provider?.reportOutgoingCall(with: id, connectedAt: Date())
        }
    }

    /// The call is over for a reason of its own, not because the person ended it in iOS.
    func ended(_ id: UUID, _ why: CXCallEndedReason) {
        answering.removeValue(forKey: id)?.fail()
        if live.remove(id) != nil { provider?.reportCall(with: id, endedAt: Date(), reason: why) }
        if changesWaiting {
            // Once VoiceCalls has let go of it.
            Task { apply() }
        }
    }

    /// The person ended it in Totality. iOS hears first and passes it back, and if it won't, the call still ends.
    func end(_ id: UUID) async {
        if live.contains(id), await request(CXEndCallAction(call: id)) { return }
        await calls.hangUp(id)
    }

    func mute(_ id: UUID, _ on: Bool) {
        Task {
            if await !request(CXSetMutedCallAction(call: id, muted: on)) { calls.setMuted(on) }
        }
    }

    private func request(_ action: CXCallAction) async -> Bool {
        await withCheckedContinuation { done in
            controller.request(CXTransaction(action: action)) { @Sendable error in done.resume(returning: error == nil) }
        }
    }

    @objc private nonisolated func routeChanged() {
        Task { @MainActor in VoiceCalls.shared.routeChanged() }
    }

    // MARK: How a call looks

    private static func configuration() -> CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = CallSettings.shared.showsInRecents
        configuration.iconTemplateImageData = icon
        return configuration
    }

    /// The T on the in-call screen's Totality button. iOS uses only its shape.
    private static let icon: Data? = {
        let side = CGSize(width: 40, height: 40)
        return UIGraphicsImageRenderer(size: side).image { _ in
            let letter = NSAttributedString(string: "T", attributes: [.font: UIFont(name: "GeistSerif-Regular", size: 38) ?? UIFont.systemFont(ofSize: 34)])
            let size = letter.size()
            letter.draw(at: CGPoint(x: (side.width - size.width) / 2, y: (side.height - size.height) / 2))
        }.pngData()
    }()

    /// The person's username where it's known, so a call in Recents can be called back.
    private static func handle(name: String, person: String?) -> CXHandle {
        CXHandle(type: .generic, value: person.map(MessagesUsername.display) ?? name)
    }

    private static func update(name: String, person: String?) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = handle(name: name, person: person)
        update.localizedCallerName = name
        update.hasVideo = false
        update.supportsHolding = true
        update.supportsDTMF = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        return update
    }

    /// Who a tapped Recents entry was with.
    static func handle(in activity: NSUserActivity) -> String? {
        (activity.interaction?.intent as? INStartCallIntent)?.contacts?.first?.personHandle?.value
    }
}

/// What went wrong reporting a call, taken off iOS's own error so it can cross to the main actor.
private struct CallReportFailure: Sendable {
    let isRepeat: Bool
    init(_ error: any Error) {
        isRepeat = (error as? CXErrorCodeIncomingCallError)?.code == .callUUIDAlreadyExists
    }
}

/// PushKit's completion block, which isn't marked as safe to call from another queue but is.
private struct PushDone: @unchecked Sendable {
    let run: () -> Void
}

// Both are set up on the main queue, so everything below arrives there.
extension CallRinger: @preconcurrency PKPushRegistryDelegate {
    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP, !isSignedOut, UserDefaults.standard.bool(forKey: Self.onKey) else { return }
        register(pushCredentials.token)
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        Task { await takeBack() }
    }

    func pushRegistry(
        _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        // Whatever else is true, a call has to be reported, so this never returns early.
        if provider == nil, mayRing { turnOn() }
        let plan = calls.plan(for: CallPush(payload.dictionaryPayload), isOn: provider != nil)
        let reporter: CXProvider
        if let provider {
            reporter = provider
        } else {
            // Ringing is off, and this doesn't turn it back on. The plan can only be to end this call.
            let configuration = Self.configuration()
            configuration.includesCallsInRecents = false
            reporter = CXProvider(configuration: configuration)
            reporter.setDelegate(self, queue: nil)
            reporters[plan.report] = reporter
        }
        let done = PushDone(run: completion)
        let update = Self.update(name: plan.caller?.name ?? CallRules.unknownCaller, person: plan.caller?.person)
        let id = plan.report
        // Taken up before iOS answers, so the same call arriving over the chat meanwhile isn't a second one.
        if case .ring(let push) = plan.next {
            live.insert(id)
            calls.rang(push, caller: plan.caller)
        }
        reporter.reportNewIncomingCall(with: id, update: update) { @Sendable error in
            let failure = error.map(CallReportFailure.init)
            Task { @MainActor in
                CallRinger.shared.reported(plan, failure)
                done.run()
            }
        }
    }

    private func reported(_ plan: RingPlan, _ failure: CallReportFailure?) {
        switch plan.next {
        case .already: break
        case .ring: reported(plan.report, failure)
        case .end(let ending):
            let reporter = reporters.removeValue(forKey: plan.report)
            if failure == nil {
                (reporter ?? provider)?.reportCall(with: plan.report, endedAt: Date(), reason: ending.isMissed ? .unanswered : .failed)
            }
            reporter?.invalidate()
            switch ending {
            case .tooLate(let push): calls.missed(push, caller: plan.caller, busy: false)
            case .busy(let push): calls.missed(push, caller: plan.caller, busy: true)
            case .malformed, .signedOut, .blocked, .finished, .off, .otherAccount: break
            }
        }
    }
}

private extension RingPlan.Ending {
    var isMissed: Bool {
        switch self {
        case .tooLate, .busy: true
        case .malformed, .signedOut, .blocked, .finished, .off, .otherAccount: false
        }
    }
}

extension CallRinger: @preconcurrency CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        guard provider === self.provider else { return }
        live.removeAll()
        answering.removeAll()
        guard let id = calls.call?.id else { return }
        Task { await calls.hangUp(id) }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard calls.call?.id == action.callUUID else { return action.fail() }
        prepareAudio()
        action.fulfill()
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
    }

    /// Set before iOS turns the audio on, as CallKit asks.
    private func prepareAudio() {
        configureManualAudio()
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
    }

    /// Fulfilled once the two phones are connected. Until then iOS shows "connecting…".
    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard calls.call?.id == action.callUUID else { return action.fail() }
        prepareAudio()
        answering[action.callUUID] = action
        Task { await calls.answer() }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        let id = action.callUUID
        live.remove(id)
        answering.removeValue(forKey: id)?.fail()
        action.fulfill()
        Task { await calls.hangUp(id) }
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        guard calls.call?.id == action.callUUID else { return action.fail() }
        calls.setMuted(action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        guard calls.call?.id == action.callUUID else { return action.fail() }
        calls.setHeld(action.isOnHold)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        guard let answer = action as? CXAnswerCallAction, answering.removeValue(forKey: answer.callUUID) != nil else { return }
        Task { await calls.hangUp(answer.callUUID) }
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        guard provider === self.provider else { return }
        configureManualAudio()
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        RTCAudioSession.sharedInstance().isAudioEnabled = true
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        guard provider === self.provider else { return }
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
    }
}

/// Time iOS gives the app to finish something after it leaves the screen.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
