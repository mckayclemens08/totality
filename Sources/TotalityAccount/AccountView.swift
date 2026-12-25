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
    private let onClose: () -> Void

    public init(
        model: AccountModel, activity: AccountActivity? = nil,
        onOpenActivity: ((ModuleID) -> Void)? = nil, opensRecoveryKey: Bool = false, onClose: @escaping () -> Void
    ) {
        self.model = model
        self.activity = activity
        self.onOpenActivity = onOpenActivity
        self.opensRecoveryKey = opensRecoveryKey
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            if case .signedIn(let username) = model.phase {
                AccountPage(
                    model: model, username: username, activity: activity,
                    onOpenActivity: onOpenActivity, opensRecoveryKey: opensRecoveryKey, onClose: onClose
                )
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
