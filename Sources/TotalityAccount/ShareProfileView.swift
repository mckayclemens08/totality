import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import TotalityCore
import TotalityUI

/// Your card, a QR code, and your link. Opening it is the choice to share, so the web page goes up then,
/// with a way to take it down again. Only what's already public is on it.
struct ShareProfileView: View {
    let model: AccountModel
    var isSheet = false
    let onDone: () -> Void
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                if let profile = model.profile {
                    content(for: profile)
                } else {
                    LoadingCard("Share your profile", status: "Loading your profile")
                }
            }
            .padding(Space.s4)
        }
        .modifier(ProfileScreenHeader(title: "Share your profile", isSheet: isSheet, onClose: onDone) { EmptyView() })
        .background(Backdrop())
        .task {
            if model.webPage != true { await model.setWebPage(published: true) }
        }
    }

    @ViewBuilder private func content(for profile: Profile) -> some View {
        let link = ProfileLink.web(for: profile.username)
        let theme = Theme.current
        if model.webPage == true {
            VStack(spacing: Space.s4) {
                ProfileQRCode(url: link)
                    .frame(maxWidth: 210)
                Text("usetotality.com/@\(profile.username)")
                    .font(Typeface.tileRow.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.s4)
            .itemCard()

            GlassGroup {
                Button {
                    Clipboard.copy(link.absoluteString)
                    copied = true
                    Haptics.play(.toggle)
                } label: {
                    HStack {
                        Text(copied ? "Link copied" : "Copy link")
                            .font(Typeface.tileRow.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button { openURL(link) } label: {
                    HStack {
                        Text("See it as others do")
                            .font(Typeface.tileRow.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        Chevron()
                    }
                    .padding(.vertical, Space.s2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    Task { if await model.setWebPage(published: false) { onDone() } }
                } label: {
                    HStack {
                        Text("Stop sharing")
                            .font(Typeface.tileRow.weight(.semibold))
                            .foregroundStyle(theme.danger.color)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isChangingWebPage)
            }
        } else if let problem = model.webPageProblem, !model.isChangingWebPage {
            AccountDetail(text: "Your page didn't go up. \(problem)")
            HeaderPill("Try again") { Task { await model.setWebPage(published: true) } }
        } else {
            LoadingCard("Share your profile", status: "Putting your page on the web")
        }
    }
}

/// A QR code for a link, always dark on a white card: plenty of scanners can't read one drawn light on dark.
struct ProfileQRCode: View {
    /// As wide as the cards around it, up to a size that's easy to scan.
    private static let widest = Space.s8 * 6

    let url: URL
    var label = "QR code for your profile link"

    var body: some View {
        let theme = Theme.light
        Group {
            if let image = Self.mask(for: url) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .renderingMode(.template)
                    .foregroundStyle(theme.textPrimary.color)
            } else {
                Image(systemName: "qrcode").font(Typeface.display)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .padding(Space.s4)
        .frame(maxWidth: Self.widest)
        .background(theme.accentOn.color, in: RoundedRectangle(cornerRadius: Radius.md))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .accessibilityLabel(label)
    }

    /// The code's dark squares as opaque pixels and the rest clear, so it can take any colour.
    nonisolated static func mask(for url: URL) -> CGImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(url.absoluteString.utf8)
        code.correctionLevel = "M"
        let invert = CIFilter.colorInvert()
        invert.inputImage = code.outputImage
        let alpha = CIFilter.maskToAlpha()
        alpha.inputImage = invert.outputImage
        guard let output = alpha.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

/// Someone else's profile, opened from their link. It shows only what their profile makes public, and
/// their photo only as this device rebuilt it.
public struct OtherProfileView: View {
    private let model: AccountModel
    private let username: String
    private let onDone: () -> Void
    @SwiftUI.State private var phase = PersonProfileView.Phase.loading

    public init(model: AccountModel, username: String, onDone: @escaping () -> Void) {
        self.model = model
        self.username = username
        self.onDone = onDone
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                PersonProfileView(username: username, phase: phase, onRetry: isSignedIn ? { Task { await load() } } : nil)
            }
            .background(Backdrop())
            .sheetHeader("@\(username)", onClose: onDone)
        }
        .tint(theme.accent.color)
        .task { await load() }
    }

    private var isSignedIn: Bool {
        if case .signedIn = model.phase { true } else { false }
    }

    private func load() async {
        guard isSignedIn else {
            phase = .failed("Sign in to see profiles on Totality.")
            return
        }
        phase = .loading
        do {
            phase = try await model.lookUp(username).map(PersonProfileView.Phase.found) ?? .missing
        } catch {
            phase = .failed("That profile didn't load.")
        }
    }
}
