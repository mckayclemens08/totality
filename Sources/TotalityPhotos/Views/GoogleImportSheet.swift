import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// Add from Google Photos: choose the Google account, pick in Google Photos, and come back. It says
/// first what Google gives and what it doesn't.
struct GoogleImportSheet: View {
    let model: PhotosModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var albumName = ""
    @State private var connections: [GoogleConnection] = []

    var body: some View {
        let theme = Theme.current
        PhotoSheetLayout("Google Photos", onClose: close) {
            switch model.googleState {
            case .idle, .problem:
                if case .problem(let message) = model.googleState {
                    StateBanner(message, systemImage: "exclamationmark.triangle")
                }
                if model.isGoogleBusy {
                    GlassGroup { ProgressView("Stopping…") }
                }
                GlassGroup {
                    TextField("Put them in an album (optional)", text: $albumName, prompt: .prompt("Put them in an album (optional)"))
                        .raisedField()
                }
                Text("Google doesn't say which album something came from, so name one here to keep them together.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        ForEach(connections, id: \.address) { connection in
                            HeaderPill("Choose with \(connection.address)", expands: true) { start(connection.address) }
                                .disabled(model.isGoogleBusy)
                        }
                        HeaderPill(connections.isEmpty ? "Choose in Google Photos" : "Use another Google account", expands: true) {
                            start(nil)
                        }
                        .disabled(model.isGoogleBusy)
                    }
                }
                Text("You pick photos, videos or albums in Google Photos, up to 2,000 at a time. They come from Google straight to this device and are sealed here before they upload. Google removes where photos were taken, and videos come as Google's re-encoded copy. Your Google Photos library isn't changed, and Totality keeps nothing else from Google.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            case .connecting:
                GlassGroup { ProgressView("Connecting to Google…") }
            case .picking:
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Pick in Google Photos, then come back here. Totality waits for you.")
                        Button("Stop", role: .destructive) { model.stopGoogleImport() }
                            .buttonStyle(TextPress())
                            .foregroundStyle(theme.danger.color)
                    }
                }
            case .bringing(let done, let total):
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        if total > 0 {
                            ProgressView(value: Double(done), total: Double(total)) { Text("Bringing in \(done) of \(total)") }
                        } else {
                            ProgressView("Getting what you picked…")
                        }
                        Button("Stop", role: .destructive) { model.stopGoogleImport() }
                            .buttonStyle(TextPress())
                            .foregroundStyle(theme.danger.color)
                    }
                }
                Text("What's already in stays if you stop, and is skipped if you pick it again.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            case .finished(let report):
                GlassGroup { Text(PhotosModel.googleSummary(report)) }
            }
        }
        .sheetFitsContent()
        .task { connections = model.googleConnections() }
    }

    private func close() {
        model.clearGoogleImport()
        dismiss()
    }

    private func start(_ account: String?) {
        let session = webAuthenticationSession
        let open = openURL
        let name = albumName
        Task {
            await model.importFromGoogle(account: account, albumName: name.isEmpty ? nil : name, signIn: { page, scheme in
                try await session.authenticate(using: page, callbackURLScheme: scheme, preferredBrowserSession: .shared)
            }, open: { open($0) })
            connections = model.googleConnections()
        }
    }
}
