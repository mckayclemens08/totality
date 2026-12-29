import SwiftUI
import TotalityCore
import TotalityUI

/// The public profile: who you are to other people, and the way to change it. Reached from the Account page.
struct ProfileSummary: View {
    let model: AccountModel
    let onEdit: () -> Void
    let onShare: () -> Void

    var body: some View {
        if let profile = model.profile {
            ProfileHeader(profile: profile, backgroundStore: model.backgroundStore)
            // Every account's username is also its mail address, for good.
            AddressLine("Your email address", address: MailDomain.address(for: profile.username))
                .padding(Space.s4)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
            HStack(spacing: Space.s3) {
                AccountButton(title: "Edit profile", isWorking: false, action: onEdit)
                AccountButton(title: "Share profile", isWorking: false, action: onShare)
            }
        } else if model.profileFailed {
            AccountDetail(text: "Your profile didn't load.")
            HeaderPill("Try again") { Task { await model.loadProfile() } }
        } else {
            LoadingCard("Profile", status: "Loading your profile")
        }
    }
}

struct ProfileHeader: View {
    let profile: Profile
    var backgroundStore: (any ProfileBackgroundStore)? = nil
    @State private var image: CGImage?
    @State private var loadedKey: String?
    @State private var failed = false
    @State private var attempt = 0

    init(profile: Profile, backgroundStore: (any ProfileBackgroundStore)? = nil) {
        self.profile = profile
        self.backgroundStore = backgroundStore
    }

    private var drawsCover: Bool { backgroundStore != nil }
    private var showsPhoto: Bool { image != nil && loadedKey == profile.backgroundKey }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: drawsCover ? .leading : .center, spacing: Space.s2) {
            ProfilePicture(url: profile.avatarURL, name: profile.displayName ?? profile.username)
                .padding(.bottom, Space.s2)
            Text(profile.displayName ?? "@\(profile.username)")
                .font(Typeface.title)
                .foregroundStyle(showsPhoto ? ProfileBackgroundStyle.ink.color : theme.textPrimary.color)
            if profile.displayName != nil {
                Text("@\(profile.username)")
                    .font(Typeface.callout)
                    .foregroundStyle(showsPhoto ? ProfileBackgroundStyle.secondaryInk.color : theme.textSecondary.color)
            }
            if let bio = profile.bio {
                Text(bio)
                    .font(Typeface.body)
                    .foregroundStyle(showsPhoto ? ProfileBackgroundStyle.ink.color : theme.textPrimary.color)
                    .padding(.top, Space.s2)
            }
            ProfileLinkChips(stored: profile.links)
                .padding(.top, Space.s2)
        }
        .multilineTextAlignment(drawsCover ? .leading : .center)
        .frame(maxWidth: .infinity, alignment: drawsCover ? .leading : .center)
        .padding(drawsCover ? Space.s4 : 0)
        .background {
            if drawsCover {
                GeometryReader { geometry in
                    ZStack {
                        theme.surface.color
                        if showsPhoto, let image {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                            ProfileBackgroundStyle.scrim.color
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.lg))
                .accessibilityHidden(true)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: Space.s1) {
            if failed {
                HeaderPill("Load the background again", systemImage: "arrow.clockwise") { attempt += 1 }
            }
        }
        .task(id: "\(profile.backgroundKey ?? "")/\(attempt)") {
            image = nil
            loadedKey = nil
            failed = false
            guard let key = profile.backgroundKey, let backgroundStore else { return }
            do {
                let data = try await backgroundStore.backgroundPhoto(key)
                let decoded = await Task.detached { ProfileBackgroundPhoto.decode(data) }.value
                try Task.checkCancellation()
                image = decoded
                loadedKey = key
                failed = decoded == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct ProfilePicture: View {
    let url: URL?
    /// Whose initials stand in for a photo.
    let name: String
    var diameter = Space.s8 * 1.5

    var body: some View {
        let theme = Theme.current
        Group {
            if let url {
                RemoteDownsampledImage(url: url, maxPixels: diameter * 3) {
                    ProgressView()
                } failure: {
                    placeholder
                }
            } else {
                placeholder
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .neumorphic(.raised, in: Circle())
        .foregroundStyle(theme.textSecondary.color)
        .accessibilityLabel("Profile photo")
    }

    private var placeholder: some View {
        PersonFace(photo: nil, name: name, diameter: diameter)
    }
}

/// Photo changes save straight away, like they do on other apps. The name and bio wait for Save.
struct EditProfileView: View {
    let model: AccountModel
    /// On its own in a sheet, rather than pushed from Account.
    let isSheet: Bool
    let onDone: () -> Void
    @State private var displayName: String
    @State private var bio: String
    @State private var links: [String]
    @State private var choosingPhoto = false

    init(model: AccountModel, isSheet: Bool = false, onDone: @escaping () -> Void) {
        self.model = model
        self.isSheet = isSheet
        self.onDone = onDone
        _displayName = State(initialValue: model.profile?.displayName ?? "")
        _bio = State(initialValue: model.profile?.bio ?? "")
        _links = State(initialValue: model.profile?.links ?? [])
    }

    /// One grouped card for links with "+ Add a link" and "N of 5" (approved `profile-edit-light.jpg`).
    @ViewBuilder
    private func linkFields(_ theme: Theme) -> some View {
        GlassGroup {
            ForEach(links.indices, id: \.self) { index in
                HStack(spacing: Space.s3) {
                    Image(systemName: "link")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.blue.color)
                        .accessibilityHidden(true)
                    TextField("example.com", text: $links[index], prompt: .prompt("example.com"))
                        .modifier(LinkEntry())
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Button { links.remove(at: index) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove link")
                }
                .padding(.vertical, Space.s2)
            }
            if links.count < ProfileLinks.maximumCount {
                Button { links.append("") } label: {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "plus")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                            .accessibilityHidden(true)
                        Text("Add a link")
                            .font(Typeface.tileRow.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        Text("\(links.count) of \(ProfileLinks.maximumCount)")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.vertical, Space.s2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @State private var editingBackground = false
    @State private var sharingProfile = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                // Approved `profile-edit-light.jpg`: landscape banner with overlapping centered portrait.
                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        Button {
                            if model.backgroundStore != nil { editingBackground = true }
                        } label: {
                            SceneArt(SceneArt.trailName)
                                .frame(height: 150)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.backgroundStore == nil)
                        .padding(.bottom, 42)
                        .accessibilityLabel(model.backgroundStore != nil ? "Change profile background" : "Profile banner")

                        Button { choosingPhoto = true } label: {
                            ProfilePicture(
                                url: model.profile?.avatarURL,
                                name: model.profile?.displayName ?? model.profile?.username ?? "",
                                diameter: 88
                            )
                            .overlay(Circle().stroke(theme.bg.color, lineWidth: 3))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(model.profile?.avatarURL == nil ? "Add photo" : "Change photo")
                    }
                    if model.profile?.avatarURL != nil {
                        Button("Remove photo", role: .destructive) { Task { await model.removePhoto() } }
                            .font(Typeface.caption)
                            .padding(.top, Space.s1)
                    }
                }
                .disabled(model.isWorking)
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Name")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.leading, Space.s1)
                    TextField("Name", text: $displayName, prompt: .prompt("Name"))
                        .modifier(ProfileField())
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Bio")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.leading, Space.s1)
                    TextField("Bio", text: $bio, prompt: .prompt("Bio"), axis: .vertical)
                        .lineLimit(2...4)
                        .modifier(ProfileField())
                }
                linkFields(theme)
                Button { sharingProfile = true } label: {
                    HStack(spacing: Space.s2) {
                        Image(systemName: "square.and.arrow.up")
                            .font(Typeface.callout.weight(.semibold))
                        Text("Share")
                            .font(Typeface.tileRow.weight(.semibold))
                    }
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .neumorphic(.raised, in: Capsule())
                }
                .buttonStyle(SoftPress())

                AccountDetail(text: "Your name, photo, bio, and links are public and aren't encrypted.")
                if let notice = model.notice {
                    Text(notice)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                }
            }
            .padding(Space.s4)
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(ProfileScreenHeader(title: "Your profile", isSheet: isSheet, onClose: onDone) {
            if model.isWorking {
                ProgressView()
            } else {
                HeaderButton("Save", systemImage: "checkmark") {
                    Task {
                        if await model.saveProfile(displayName: displayName, bio: bio, links: links) { onDone() }
                    }
                }
            }
        })
        .background(Backdrop())
        .sheet(isPresented: $editingBackground) {
            if let store = model.backgroundStore {
                ProfileBackgroundEditor(store: store, key: model.profile?.backgroundKey,
                                        name: model.profile?.displayName ?? model.profile?.username ?? "Profile") {
                    model.didChangeBackground($0)
                }
            }
        }
        .sheet(isPresented: $sharingProfile) {
            ShareProfileView(model: model, isSheet: true) { sharingProfile = false }
                .presentationDetents([.fraction(0.76), .large])
        }
        .onAppear { model.notice = nil }
        .photoChooser(isPresented: $choosingPhoto) { media in
            if case .photo(let picture, _)? = media.first {
                await model.setPhoto(picture)
            } else {
                model.notice = "That picture can't be used. Try another."
            }
        }
    }
}

/// The header these screens share: a ✕ on their own in a sheet, a chevron when pushed from Account.
struct ProfileScreenHeader<Action: View>: ViewModifier {
    let title: String
    let isSheet: Bool
    let onClose: () -> Void
    @ViewBuilder let action: () -> Action

    func body(content: Content) -> some View {
        if isSheet {
            content.sheetHeader(title, onClose: onClose, action: action)
        } else {
            content.pushedHeader(title, action: action)
        }
    }
}

/// Web-address keyboard, no capital letters, no autocorrect.
private struct LinkEntry: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        content.autocorrectionDisabled()
        #endif
    }
}

private struct ProfileField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(Typeface.body)
            .raisedField()
    }
}

struct AccountDetail: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct AccountButton: View {
    let title: String
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        HeaderPill(title, isProminent: true, expands: true, action: action)
            .opacity(isWorking ? 0 : 1)
            .overlay { if isWorking { ProgressView() } }
            .disabled(isWorking)
    }
}
