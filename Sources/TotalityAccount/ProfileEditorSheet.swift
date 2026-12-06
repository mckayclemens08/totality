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
            switch mode {
            case .edit: EditProfileView(model: model, onDone: onDone)
            case .share: ShareProfileView(model: model, onDone: onDone)
            }
        }
    }
}
