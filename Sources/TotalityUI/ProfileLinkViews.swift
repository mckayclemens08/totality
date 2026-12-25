import SwiftUI
import TotalityCore
#if canImport(SafariServices) && canImport(UIKit)
import SafariServices
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Opens `http`/`https` links in Safari specifically rather than handing off to whichever third-party
/// browser happens to be set as the system default.
public enum SafariLauncher {
    private static let safariBundleID = "com.apple.Safari"

    @MainActor
    @discardableResult
    public static func open(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        #if canImport(SafariServices) && canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow)?
            .rootViewController
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        else { return false }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        top.present(SFSafariViewController(url: url, configuration: configuration), animated: true)
        return true
        #elseif os(macOS)
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: safariBundleID) {
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return false
        #else
        return false
        #endif
    }
}

/// A profile's links as tappable chips under the bio. Each shows only the site's name, never the whole
/// address, and routes through the active outbound `openURL` handler so Totality/Safari and post link
/// rules match Social posts. Links are checked again here, so nothing unsafe from the server can show.
public struct ProfileLinkChips: View {
    let links: [URL]
    @Environment(\.openURL) private var openURL

    public init(stored: [String]?) {
        self.links = ProfileLinks.safe(stored)
    }

    public var body: some View {
        let theme = Theme.current
        return Group {
            if !links.isEmpty {
                ProfileChipFlow(spacing: Space.s2) {
                    ForEach(links, id: \.absoluteString) { link in
                        Button {
                            openURL(link)
                        } label: {
                            HStack(spacing: Space.s1) {
                                Image(systemName: "link").font(Typeface.micro)
                                Text(ProfileLinks.domain(of: link)).font(Typeface.callout).lineLimit(1)
                            }
                            .foregroundStyle(theme.accent.color)
                            .padding(.horizontal, Space.s3)
                            .padding(.vertical, Space.s2)
                            .frame(minHeight: Space.s6)
                            .neumorphic(.raised, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Link to \(ProfileLinks.domain(of: link))")
                    }
                }
            }
        }
    }
}

/// Chips that wrap onto the next line, centred or leading as the container asks.
struct ProfileChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in arrange(width: bounds.width, subviews).frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            // Half a point to spare: it's placed in the width it asked for, rounded to the screen's pixels, and a hair
            // less than that would send the last one down onto whatever is below.
            if x > 0, x + size.width > width + 0.5 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}
