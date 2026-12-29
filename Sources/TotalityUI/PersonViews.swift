import ImageIO
import SwiftUI
import TotalityCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Someone's face: their profile photo on a raised disc, or their initials when there's no photo.
/// The photo is always one `SafeAvatar` rebuilt on this device.
public struct PersonFace: View {
    let photo: Data?
    let name: String
    let diameter: CGFloat
    let overPhoto: Bool

    public init(photo: Data?, name: String, diameter: CGFloat = Space.s7, overPhoto: Bool = false) {
        self.photo = photo
        self.name = name
        self.diameter = diameter
        self.overPhoto = overPhoto
    }

    public var body: some View {
        let theme = Theme.current
        let image = Self.image(from: photo)
        #if DEBUG
        let sampleFaceURL: URL? = image == nil ? DebugSampleAssets.faceURL(initials: PublicProfile.initials(of: name)) : nil
        #else
        let sampleFaceURL: URL? = nil
        #endif
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if let sampleFaceURL {
                #if DEBUG
                SceneArt(fileURL: sampleFaceURL)
                #endif
            } else {
                Text(PublicProfile.initials(of: name))
                    .font(diameter > Space.s7 ? Typeface.title : Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(Space.s1 / 2)
                    .fixedIcon()
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .background {
            if overPhoto {
                Circle().fill(theme.surface.color)
                    .overlay { Circle().strokeBorder(ProfileBackgroundStyle.ink.color, lineWidth: Space.s1 / 2) }
            } else if image == nil && sampleFaceURL == nil {
                // Initials need a visible disc: a raised clear circle vanishes on dark glass (owner, 2026-12-06).
                // The rim keeps it visible on a chosen row, whose wash is the same colour.
                Circle().fill(theme.highlight.color).overlay { Circle().strokeBorder(theme.highlightStrong.color, lineWidth: Space.hairline) }
            } else {
                Color.clear.neumorphic(.raised, in: Circle())
            }
        }
        .accessibilityHidden(true)
    }

    static func image(from data: Data?) -> CGImage? {
        guard let data else { return nil }
        #if canImport(UIKit)
        if let cg = UIImage(data: data)?.cgImage { return cg }
        #elseif canImport(AppKit)
        if let ns = NSImage(data: data),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
        #endif
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// Someone else's public profile: photo, name, handle and bio, with what can be done from it. Account
/// and Messages both show it, so neither has to import the other.
public struct PersonProfileView: View {
    public enum Phase: Equatable {
        case loading
        case found(PublicProfile)
        /// There's no profile this account can see.
        case missing
        /// It couldn't be fetched, and nothing was saved from before.
        case failed(String)
    }

    let username: String
    let phase: Phase
    let onMessage: (() -> Void)?
    let onRetry: (() -> Void)?
    @State private var copied = false

    public init(username: String, phase: Phase, onMessage: (() -> Void)? = nil, onRetry: (() -> Void)? = nil) {
        self.username = username
        self.phase = phase
        self.onMessage = onMessage
        self.onRetry = onRetry
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s4) {
            switch phase {
            case .loading:
                PersonFace(photo: nil, name: username, diameter: Space.s8 * 1.5)
                ProgressView()
            case .found(let profile):
                PersonFace(photo: profile.photo, name: profile.name, diameter: Space.s8 * 1.5)
                // The header already says their username.
                if profile.name != profile.username {
                    Text(profile.name)
                        .font(Typeface.title)
                        .foregroundStyle(theme.textPrimary.color)
                }
                if let bio = profile.bio, !bio.isEmpty {
                    Text(bio)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                }
            case .missing:
                PersonFace(photo: nil, name: username, diameter: Space.s8 * 1.5)
                Text("@\(username) hasn't set up a profile yet.")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
            case .failed(let reason):
                PersonFace(photo: nil, name: username, diameter: Space.s8 * 1.5)
                Text(reason)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                if let onRetry {
                    HeaderPill("Try again", action: onRetry)
                }
            }
            VStack(spacing: Space.s2) {
                if let onMessage {
                    HeaderPill("Message", systemImage: "bubble.left.fill", isProminent: true, expands: true, action: onMessage)
                }
                HeaderPill(copied ? "Copied" : "Copy username", systemImage: copied ? "checkmark" : "at", expands: true) {
                    copied = Clipboard.copy("@\(username)")
                }
            }
            .padding(.top, Space.s2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(Space.s4)
    }
}

/// Someone's role in something shared, and what its owner may do about it.
public struct RoleMenu: View {
    let role: SharedRole
    let onMakeOwner: (() -> Void)?
    let onChange: (SharedRole) -> Void
    let onRemove: () -> Void

    /// `onMakeOwner` is given only when they can be made the owner.
    public init(role: SharedRole, onMakeOwner: (() -> Void)? = nil, onChange: @escaping (SharedRole) -> Void, onRemove: @escaping () -> Void) {
        self.role = role
        self.onMakeOwner = onMakeOwner
        self.onChange = onChange
        self.onRemove = onRemove
    }

    public var body: some View {
        Menu {
            Picker("Role", selection: Binding(get: { role }, set: onChange)) {
                Text(SharedRole.editor.name).tag(SharedRole.editor)
                Text(SharedRole.viewer.name).tag(SharedRole.viewer)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if let onMakeOwner { Button("Make owner", action: onMakeOwner) }
            Button("Remove", role: .destructive, action: onRemove)
        } label: {
            HStack(spacing: Space.s1) {
                Text(role.name)
                Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
            }
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.accent.color)
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
    }
}
