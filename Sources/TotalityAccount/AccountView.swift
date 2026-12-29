import SwiftUI
import TotalityCore
import TotalityUI

/// Sign in or create an account with a username and password, and the private Account page once you have.
/// There is no email.
public struct AccountView: View {
    private let model: AccountModel
    private let activity: AccountActivity?
    private let onOpenActivity: ((ModuleID) -> Void)?
    private let opensRecoveryKey: Bool
    private let showsInShell: Bool
    #if DEBUG
    private let debugRoute: String?
    #endif
    private let onClose: () -> Void

    #if DEBUG
    public init(
        model: AccountModel, activity: AccountActivity? = nil,
        onOpenActivity: ((ModuleID) -> Void)? = nil, opensRecoveryKey: Bool = false,
        showsInShell: Bool = false,
        debugRoute: String? = nil, onClose: @escaping () -> Void
    ) {
        self.model = model
        self.activity = activity
        self.onOpenActivity = onOpenActivity
        self.opensRecoveryKey = opensRecoveryKey
        self.showsInShell = showsInShell
        self.debugRoute = debugRoute
        self.onClose = onClose
    }
    #else
    public init(
        model: AccountModel, activity: AccountActivity? = nil,
        onOpenActivity: ((ModuleID) -> Void)? = nil, opensRecoveryKey: Bool = false,
        showsInShell: Bool = false,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.activity = activity
        self.onOpenActivity = onOpenActivity
        self.opensRecoveryKey = opensRecoveryKey
        self.showsInShell = showsInShell
        self.onClose = onClose
    }
    #endif

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            if case .signedIn(let username) = model.phase {
                if model.showWelcomeAfterSignUp {
                    YoureInView(model: model, onStart: model.finishWelcome)
                } else {
                    #if DEBUG
                    AccountPage(
                        model: model, username: username, activity: activity,
                        onOpenActivity: onOpenActivity, opensRecoveryKey: opensRecoveryKey,
                        showsInShell: showsInShell,
                        debugRoute: debugRoute, onClose: onClose
                    )
                    #else
                    AccountPage(
                        model: model, username: username, activity: activity,
                        onOpenActivity: onOpenActivity, opensRecoveryKey: opensRecoveryKey,
                        showsInShell: showsInShell,
                        onClose: onClose
                    )
                    #endif
                }
            } else if model.phase == .loading {
                ScrollView { LoadingCard("Account", status: "Loading your account").padding(Space.s4) }
                    .background(Backdrop())
                    .sheetHeader("Account", onClose: onClose)
            } else {
                SignInFlow(model: model, start: .signIn, onClose: onClose)
                    #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    #endif
            }
        }
        // Signing in or out drops whatever was opened from the Account page, as it did from Settings.
        .id(isSignedIn)
        .tint(theme.accent.color)
        .task { await model.load() }
    }

    private var isSignedIn: Bool {
        if case .signedIn = model.phase { true } else { false }
    }
}
