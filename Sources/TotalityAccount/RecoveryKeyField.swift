import SwiftUI
import TotalityUI

/// Where a recovery key is typed or pasted, on every screen that asks for one. It's a secure field, so iOS keeps
/// other companies' keyboards and Writing Tools out of it and it's blank in screenshots. Show puts what was
/// typed underneath for ten seconds, to check it against paper.
struct RecoveryKeyField: View {
    @Binding var typed: String
    @State private var isShown = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Recovery key")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityHidden(true)
            HStack(spacing: Space.s2) {
                SecureField("Recovery key", text: $typed, prompt: placeholder("Recovery key"))
                    .font(Typeface.code)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    // As at sign-up: without this, iOS offers a saved password here, or to save this as one.
                    .textContentType(.oneTimeCode)
                    #endif
                if !typed.isEmpty {
                    HeaderButton(isShown ? "Hide recovery key" : "Show recovery key", systemImage: isShown ? "eye.slash" : "eye") {
                        isShown.toggle()
                    }
                }
            }
            .raisedField()
            if isShown, !typed.isEmpty {
                Text(typed)
                    .font(Typeface.code)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .hiddenFromPictures()
            }
        }
        .task(id: isShown) {
            guard isShown else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { isShown = false }
        }
        .onChange(of: typed) { if typed.isEmpty { isShown = false } }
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

extension View {
    func hiddenFromPictures() -> some View { modifier(HiddenFromPictures()) }
}
