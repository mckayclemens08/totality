import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// A new post: text, up to four photos, one video, or one audio clip. You pick who sees it, each choice with its agreed
/// label, and nothing is sent until you press Post (non-negotiable 6).
struct ComposeView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case text = "Text", photo = "Photo", video = "Video", audio = "Audio"
        var id: String { rawValue }
    }

    @Bindable var model: SocialModel
    let onPublished: (SocialPost) -> Void
    let onClose: () -> Void
    @State private var kind: Kind = .text
    @State private var title = ""
    @State private var text = ""
    @FocusState private var writing: Bool
    @State private var audience: Audience = .everyone
    @State private var posting = false
    @State private var submission: (id: UUID, audience: Audience, title: String, body: String, attachments: [UUID])?
    @State private var choosingAudience = false
    @State private var photos: [Attachment] = []
    @State private var choosingPhotos = false
    @State private var preparing = false
    @State private var photoProblem: String?
    @State private var capture = AudioCapture()
    @State private var importingAudio = false
    @State private var video = VideoPick()
    /// The handed-back post on screen, kept until this one is posted or thrown away.
    @State private var restored: UUID?

    private var attachments: [Attachment] {
        switch kind {
        case .text: []
        case .photo: photos
        case .video: video.attachments
        case .audio: capture.clip.map { [$0] } ?? []
        }
    }

    var body: some View {
        let theme = Theme.current
        let tags = PostTags.find(in: title + " " + text)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    // Pick the kind first, as round glass buttons with a word under each (redesign 2026-12-05).
                    HStack(alignment: .top, spacing: 0) {
                        KindButton(title: "Photo", systemImage: "photo", isSelected: kind == .photo) { kind = .photo }
                        KindButton(title: "Video", systemImage: "video", isSelected: kind == .video) { kind = .video }
                        KindButton(title: "Words", systemImage: "text.alignleft", isSelected: kind == .text) { kind = .text }
                        if let write = model.onWriteArticle {
                            KindButton(title: "Article", systemImage: "doc.text", isSelected: false) {
                                onClose()
                                write()
                            }
                        }
                        KindButton(title: "Audio", systemImage: "mic", isSelected: kind == .audio) { kind = .audio }
                    }
                    // Five in one row: past this size their words break.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    switch kind {
                    case .text: EmptyView()
                    case .photo: photoSection
                    case .video: VideoPickSection(pick: video)
                    case .audio: audioSection
                    }
                    TextField("Title (optional)", text: $title, prompt: .prompt("Title (optional)"))
                        .font(Typeface.headline)
                        .accessibilityLabel("Optional post title")
                        .padding(.vertical, Space.s2)

                    Rectangle()
                        .fill(theme.textSecondary.color.opacity(Glass.chip))
                        .frame(height: Space.hairline)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: Space.s2) {
                        MentionEditor(text: $text, active: writing, peopleOnly: true) { words in
                            TextField("", text: words, prompt: .prompt(kind == .text ? "Write a post…" : "Write a caption…"), axis: .vertical)
                                .font(Typeface.body)
                                .lineLimit(6...20)
                                .focused($writing)
                                .accessibilityLabel(kind == .text ? "Post" : "Caption")
                        }
                        HStack(spacing: Space.s2) {
                            if !tags.isEmpty {
                                Text(tags.map { "#" + $0 }.joined(separator: " ")).foregroundStyle(theme.accent.color)
                            }
                            Spacer()
                            let limit = PostLimits.bodyLimit(hasMedia: kind != .text)
                            Text("\(text.count) / \(limit)")
                                .foregroundStyle(text.count > limit ? theme.danger.color : theme.textSecondary.color)
                        }
                        .font(Typeface.caption)
                    }
                }
                .padding(Space.s4)
                // The composer closes on acknowledgment, so keep its fields tied to the draft being sent.
                .disabled(posting)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        cancelButton
                        Text("New post").font(Typeface.title).padding(.leading, Space.s1)
                        Spacer(minLength: 0)
                        audienceButton
                        postButton
                    }
                    // A longer audience, such as Close friends, takes the title's place before it takes a second line.
                    HStack(spacing: Space.s2) {
                        cancelButton
                        Spacer(minLength: 0)
                        audienceButton
                        postButton
                    }
                    VStack(spacing: Space.s2) {
                        HStack(spacing: Space.s2) {
                            cancelButton
                            Spacer()
                            Text("New post").font(Typeface.screenTitle)
                        }
                        HStack(spacing: Space.s2) {
                            audienceButton
                            Spacer(minLength: 0)
                            postButton
                        }
                    }
                }
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .background(Backdrop())
            }
            .noticeBanner($model.notice)
            .sheet(isPresented: $choosingAudience) { audienceSheet }
            .background(Backdrop().ignoresSafeArea())
            .hidesNavigationBar()
            .picksFiles(isPresented: $importingAudio, types: [.audio]) { urls in
                if let url = urls.first { Task { await capture.pick(url) } }
            }
            .photoChooser(isPresented: $choosingPhotos, limit: MediaLimits.photos - photos.count) { await addPhotos($0) }
            .task { await takeDraft() }
        }
        .interactiveDismissDisabled(!text.isEmpty || !title.isEmpty || !photos.isEmpty || capture.clip != nil || video.source != nil || video.prepared != nil)
        .onDisappear { capture.discard(); video.discard() }
    }

    private var cancelButton: some View {
        HeaderButton("Cancel", systemImage: "xmark") {
            if let restored { Task { await model.dropReturnedPost(restored) } }
            onClose()
        }
        .disabled(posting)
    }

    private var audienceButton: some View {
        HeaderPill(audience.name, systemImage: audience.systemImage) { choosingAudience = true }
            .disabled(posting)
            .accessibilityLabel("Audience, \(audience.name)")
            .accessibilityHint(audience.label)
    }

    private var postButton: some View {
        let attachments = attachments
        return HeaderPill(posting ? "Posting…" : "Post", isProminent: true) {
            guard !posting else { return }
            posting = true
            let audience = audience
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let attachmentIDs = attachments.map(\.id)
            if submission?.audience != audience || submission?.title != title || submission?.body != text
                || submission?.attachments != attachmentIDs {
                submission = (UUID(), audience, title, text, attachmentIDs)
            }
            let submissionID = submission?.id
            Task {
                defer { posting = false }
                if let post = await model.submitPost(audience, title: title, body: text, attachments: attachments, submissionID: submissionID, mayWait: true) {
                    if let restored { await model.dropReturnedPost(restored) }
                    onPublished(post)
                }
            }
        }
        .disabled(posting || preparing || capture.state == .recording
                  || (kind != .text && attachments.isEmpty)
                  || (kind == .video && video.state != .ready)
                  || PostLimits.problem(title: title, body: text, hasMedia: !attachments.isEmpty) != nil)
    }

    private var audienceSheet: some View {
        AudienceSheet(title: "Who can see this", model: model, audience: $audience) { choosingAudience = false }
    }

    // MARK: Photos

    private var photoSection: some View {
        let theme = Theme.current
        let tile = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        return VStack(alignment: .leading, spacing: Space.s2) {
            ScrollView(.horizontal) {
                HStack(spacing: Space.s3) {
                    ForEach(photos) { photo in
                        ZStack(alignment: .topTrailing) {
                            if let image = PhotoDecode.image(photo.data, side: 320) {
                                Image(image, scale: 1, label: Text("Photo to post")).resizable().scaledToFill()
                                    .frame(width: Metric.attachment, height: Metric.attachment).clipShape(tile)
                            }
                            Button { photos.removeAll { $0.id == photo.id } } label: {
                                Image(systemName: "xmark").font(Typeface.micro)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .fixedIcon()
                                    .frame(width: Space.s6, height: Space.s6)
                                    .neumorphic(.subtle, in: Circle())
                                    .padding(Space.s1)
                                    .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton, alignment: .topTrailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityLabel("Remove this photo")
                        }
                    }
                    if photos.count < MediaLimits.photos {
                        Button { choosingPhotos = true } label: {
                            AddPhotosLabel(count: photos.count, preparing: preparing)
                        }
                        .buttonStyle(SoftPress())
                        .disabled(preparing)
                        .accessibilityLabel("Add photos")
                    }
                }
                .padding(Space.s1)
            }
            .scrollIndicators(.hidden)
            if let photoProblem {
                Text(photoProblem).font(Typeface.caption).foregroundStyle(theme.danger.color)
            } else if photos.isEmpty {
                Text("Up to \(MediaLimits.photos) photos. They're made smaller on this iPhone, and where and when they were taken is left off.")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    /// Fills the composer with a post another module started, like a hike (issue 240). The person still
    /// picks who sees it and presses Post; nothing is posted from the draft alone.
    private func takeDraft() async {
        guard let draft = model.takeComposerDraft() else {
            // A post that couldn't be sent comes back here, with its files.
            if title.isEmpty, text.isEmpty, attachments.isEmpty, let kept = await model.returnedDraft() { restore(kept) }
            return
        }
        model.notice = model.composerDraftNotice
        title = draft.title
        text = draft.body
        guard let image = draft.image else { return }
        kind = .photo
        preparing = true
        if let prepared = try? await Task.detached(priority: .userInitiated, operation: { try Attachment.photo(image) }).value {
            photos = [prepared]
        } else {
            photoProblem = "The picture couldn't be added. You can post the words alone."
        }
        preparing = false
    }

    private func restore(_ kept: (id: UUID, title: String, body: String, attachments: [Attachment])) {
        (restored, title, text) = (kept.id, kept.title, kept.body)
        let files = kept.attachments
        if let clip = files.first(where: { $0.kind == .audio }) {
            kind = .audio
            capture.restore(clip)
        } else if let film = files.first(where: { $0.kind == .video }), let cover = files.first(where: { $0.kind == .photo }) {
            kind = .video
            video.restore(VideoPrep.Prepared(video: film, cover: cover))
        } else if !files.isEmpty {
            kind = .photo
            photos = files
        }
    }

    private func addPhotos(_ media: [ChosenMedia]) async {
        guard !media.isEmpty else { return }
        preparing = true
        photoProblem = nil
        for case .photo(let data, _) in media where photos.count < MediaLimits.photos {
            do {
                let prepared = try await Task.detached(priority: .userInitiated) { try Attachment.photo(data) }.value
                photos.append(prepared)
            } catch {
                photoProblem = (error as? SocialError)?.message ?? "That photo couldn't be opened."
            }
        }
        preparing = false
    }

    // MARK: Audio

    private var audioSection: some View {
        let theme = Theme.current
        let recording = capture.state == .recording
        let seconds = capture.clip?.duration ?? capture.elapsed
        return VStack(spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                if recording { Circle().fill(theme.danger.color).frame(width: Space.s2, height: Space.s2) }
                Text(recording ? "Recording" : capture.clip == nil ? "Up to two minutes" : "Ready to post")
            }
            .font(Typeface.caption.weight(.semibold)).foregroundStyle(theme.accent.color)
            Text(ClipTime.text(seconds)).font(Typeface.number.monospacedDigit())
                .foregroundStyle(theme.textPrimary.color)
            ProgressTrack(fraction: seconds / MediaLimits.audioSeconds) { _ in }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            HStack(spacing: Space.s5) {
                RoundIcon("arrow.counterclockwise", label: "Discard recording") { capture.discard() }
                    .disabled(capture.clip == nil && !recording)
                Button {
                    if recording { capture.stop() } else { Task { await capture.start() } }
                } label: {
                    Image(systemName: recording ? "stop.fill" : "mic.fill")
                        .font(Typeface.title).foregroundStyle(theme.accentOn.color)
                        .fixedIcon()
                        .frame(width: Metric.attachmentSmall, height: Metric.attachmentSmall)
                        .background(theme.accent.color, in: Circle())
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(recording ? "Stop recording" : "Record")
                ListenBack(clip: capture.clip)
            }
            HeaderPill("Upload an audio file", systemImage: "waveform") { importingAudio = true }
                .disabled(recording)
            if case .failed(let message) = capture.state {
                Text(message).font(Typeface.caption).foregroundStyle(theme.danger.color).multilineTextAlignment(.center)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity)
        .background(theme.highlight.color, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }
}

/// The raised "+" tile at the end of the photo row, with how many are picked.
private struct AddPhotosLabel: View {
    let count: Int
    let preparing: Bool

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s1) {
            if preparing { ProgressView() } else {
                Image(systemName: "plus").font(Typeface.title).foregroundStyle(theme.accent.color)
            }
            Text("\(count) of \(MediaLimits.photos)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
        .frame(width: Metric.attachment, height: Metric.attachment)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

/// A small raised round button with one symbol.
private struct RoundIcon: View {
    let symbol: String
    let label: String
    let action: () -> Void

    init(_ symbol: String, label: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).foregroundStyle(Theme.current.textSecondary.color)
                .font(Typeface.body).fixedIcon()
                .frame(width: Space.s7, height: Space.s7)
                .neumorphic(.subtle, in: Circle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(label)
    }
}

/// Plays back the clip you just recorded or picked, before you post it.
private struct ListenBack: View {
    let clip: Attachment?
    @State private var player = ClipPlayer()

    var body: some View {
        VStack(spacing: Space.s1) {
            RoundIcon(player.playing ? "pause.fill" : "play.fill", label: player.playing ? "Pause preview" : "Play preview") {
                if let clip { player.toggle(clip.data) }
            }
            .disabled(clip == nil)
            if let problem = player.problem {
                Text(problem).font(Typeface.micro).foregroundStyle(Theme.current.danger.color)
            } else if player.length > 0 {
                Text("\(ClipTime.text(player.position)) / \(ClipTime.text(player.length))")
                    .font(Typeface.micro.monospacedDigit())
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        }
        .onChange(of: clip?.id) { player.stop() }
        .onDisappear { player.stop() }
    }
}

/// Who can see a post or a story, over the screen it's being written on. Picking one closes it.
struct AudienceSheet: View {
    let title: String
    let model: SocialModel
    @Binding var audience: Audience
    /// What else happens to it, such as when a story goes.
    var note: String?
    let onClose: () -> Void
    @State private var editingCloseFriends = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                ForEach(Audience.allCases) { choice in
                    AudienceRow(
                        audience: choice, isSelected: audience == choice,
                        isAvailable: !choice.isEncrypted || model.privateReason == nil,
                        count: choice == .closeFriends ? model.closeFriends.count : nil,
                        onEdit: choice == .closeFriends && model.privateReason == nil ? { editingCloseFriends = true } : nil
                    ) {
                        audience = choice
                        onClose()
                    }
                }
                if let reason = model.privateReason {
                    Text(reason).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                if let note {
                    Text(note).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(Space.s4)
        }
        .sheetHeader(title, onClose: onClose)
        .halfSheet()
        .sheet(isPresented: $editingCloseFriends) { CloseFriendsView(model: model) { editingCloseFriends = false } }
    }
}

/// One audience to choose: its name, who that is, and the label that says how it's kept.
struct AudienceRow: View {
    let audience: Audience
    let isSelected: Bool
    let isAvailable: Bool
    let count: Int?
    let onEdit: (() -> Void)?
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Button(action: action) {
                HStack(spacing: Space.s3) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? theme.accent.color : theme.textTertiary.color)
                        .font(Typeface.title)
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(count.map { "\(audience.name) · \($0)" } ?? audience.name)
                            .font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                        Text(audience.who).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        if audience.isEncrypted {
                            Label("End-to-end encrypted", systemImage: "lock")
                                .font(Typeface.micro)
                                .foregroundStyle(theme.success.color)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .disabled(!isAvailable)
            if let onEdit {
                HeaderPill("Edit", action: onEdit)
            }
        }
        .padding(Space.s3)
        .selectionWash(isSelected, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .neumorphic(isSelected ? .flat : .subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .opacity(isAvailable ? 1 : 0.5)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Close friends, picked from the people you follow. Saving changes who's in your encrypted Close-friends room.
struct CloseFriendsView: View {
    let model: SocialModel
    let onClose: () -> Void
    @State private var chosen: Set<String> = []
    @State private var saving = false

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            ModuleHeader("Close friends", backTitle: "Cancel", onBack: onClose) {
                HeaderPill(saving ? "Saving…" : "Save", isProminent: true) {
                    Task {
                        saving = true
                        if await model.setCloseFriends(chosen) { onClose() }
                        saving = false
                    }
                }
                .disabled(saving)
            }
            Text("Only people on this list see your Close-friends posts. People on the list can see who else is on it, and so can Totality's server.")
                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            if model.followingSet.isEmpty {
                EmptyFeed(systemImage: "person.2", title: "Follow people to choose close friends")
            }
            PageScroll {
                VStack(spacing: Space.s2) {
                    ForEach(model.followingSet.sorted(), id: \.self) { name in
                        Button {
                            if chosen.contains(name) { chosen.remove(name) } else { chosen.insert(name) }
                        } label: {
                            HStack(spacing: Space.s3) {
                                PersonFace(photo: model.photos[name], name: name, diameter: Space.s6)
                                Text(Handle.display(name)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                Spacer()
                                Image(systemName: chosen.contains(name) ? "star.circle.fill" : "circle")
                                    .foregroundStyle(chosen.contains(name) ? theme.accent.color : theme.textTertiary.color)
                            }
                            .padding(Space.s3)
                            .toggleSurface(chosen.contains(name), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(chosen.contains(name) ? .isSelected : [])
                    }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .background(Backdrop().ignoresSafeArea())
        .onAppear { chosen = model.closeFriends }
    }
}

/// One kind of post in the composer's row: a round glass button, solid ink when chosen, with its name under it.
private struct KindButton: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            VStack(spacing: Space.s2) {
                Image(systemName: systemImage)
                    .font(Typeface.callout)
                    .foregroundStyle(isSelected ? theme.accentOn.color : theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s7, height: Space.s7)
                    .background {
                        if isSelected { Circle().fill(theme.accent.color) }
                    }
                    .neumorphic(isSelected ? .flat : .raised, in: Circle())
                Text(title)
                    .font(Typeface.micro)
                    .foregroundStyle(isSelected ? theme.textPrimary.color : theme.textTertiary.color)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
