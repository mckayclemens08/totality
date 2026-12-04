import SwiftUI
import TotalityCore
import TotalityUI

/// Sign in or create an account with a username and password, and the private Account page once you have.
/// There is no email.
public struct AccountView: View {
    private let model: AccountModel
    private let activity: AccountActivity?
    private let onOpenActivity: ((ModuleID) -> Void)?
    private let onClose: () -> Void
    @State private var creating = false

    public init(
        model: AccountModel, activity: AccountActivity? = nil,
        onOpenActivity: ((ModuleID) -> Void)? = nil, onClose: @escaping () -> Void
    ) {
        self.model = model
        self.activity = activity
        self.onOpenActivity = onOpenActivity
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            if case .signedIn(let username) = model.phase {
                AccountPage(
                    model: model, username: username, activity: activity,
                    onOpenActivity: onOpenActivity, onClose: onClose
                )
            } else {
                signIn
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

    private var signIn: some View {
        Group {
            #if os(iOS)
            // Keep sign-in notices above the keyboard.
            ScrollViewReader { proxy in
                ScrollView { form }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: model.notice) {
                        guard model.notice != nil else { return }
                        withMotion(Motion.snappy) { proxy.scrollTo(SignInForm.noticeID, anchor: .bottom) }
                    }
            }
            #else
            ScrollView { form }
            #endif
        }
        .background(Backdrop())
        .navigationTitle("Account")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Account")
                    .font(Typeface.headline)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", action: onClose)
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            switch model.phase {
            case .loading:
                ProgressView("Loading your account")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .frame(maxWidth: .infinity)
            case .signedOut:
                SignInForm(model: model, creating: $creating)
            case .signedIn:
                EmptyView()
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
