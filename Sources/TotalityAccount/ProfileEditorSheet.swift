import SwiftUI
import TotalityUI

/// Editing or sharing your public profile, opened from outside Account (Social's Edit profile and Share,
/// redesign 2026-12-05). The same screens Account's Profile page pushes, in their own sheet.
public struct ProfileEditorSheet: View {
    public enum Mode: String, Identifiable, Sendable {
        case edit, share
        public var id: String { rawValue }
    }

    let model: AccountModel
    let mode: Mode
    let onDone: () -> Void

    public init(model: AccountModel, mode: Mode, onDone: @escaping () -> Void) {
        self.model = model
        self.mode = mode
        self.onDone = onDone
    }

    public var body: some View {
        NavigationStack {
            // Account may never have been opened, so the profile is fetched here first. The editor starts from
            // what it's given: opened without a profile it showed blanks, and saving would have cleared the real one.
            if model.profile != nil {
                switch mode {
                case .edit: EditProfileView(model: model, isSheet: true, onDone: onDone)
                case .share: ShareProfileView(model: model, isSheet: true, onDone: onDone)
                }
            } else {
                Group {
                    if model.profileFailed {
                        ProblemCard("Your profile didn’t load", systemImage: "exclamationmark.triangle", detail: "Check your connection.") {
                            HeaderPill("Try again") { Task { await model.loadProfile() } }
                        }
                    } else {
                        LoadingCard("Profile", status: "Loading your profile")
                    }
                }
                .statePage()
                .sheetHeader(mode == .edit ? "Edit profile" : "Share profile", onClose: onDone)
                .background(Backdrop())
                .task { await model.loadProfile() }
            }
        }
    }
}
