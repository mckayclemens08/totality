import SwiftUI
import TotalityUI

struct LockedPDF {
    let source: PDFSource
    let file: ReaderFile
}

/// Asks for a PDF's own password. It's handed to the file and nowhere else.
struct PDFLockView: View {
    /// Says whether it opened the file.
    let unlock: (String) async -> Bool

    @State private var password = ""
    @State private var wrong = false
    @State private var opening = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Space.s4) {
                Image(systemName: "lock")
                    .font(Typeface.title)
                    .padding(Space.s4)
                    .background(theme.highlight.color, in: Circle())
                    .accessibilityHidden(true)
                Text("This PDF has a password")
                    .font(Typeface.title)
                    .multilineTextAlignment(.center)
                SecureField("Password", text: $password)
                    .autocorrectionDisabled()
                    .raisedField()
                    .onSubmit(open)
                    .onChange(of: password) { _, new in
                        if !new.isEmpty { wrong = false }
                    }
                if wrong {
                    Text("That password didn’t open it.")
                        .font(Typeface.callout)
                }
                Button("Open", action: open)
                    .buttonStyle(.borderedProminent)
                    .tint(theme.textPrimary.color)
                    .disabled(password.isEmpty || opening)
                Text("Kept encrypted with the file, so you’re asked once.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(Space.s4)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Space.s4))
            .padding(Space.s4)
        }
    }

    private func open() {
        guard !password.isEmpty, !opening else { return }
        opening = true
        let typed = password
        Task {
            if await !unlock(typed) {
                password = ""
                wrong = true
            }
            opening = false
        }
    }
}
