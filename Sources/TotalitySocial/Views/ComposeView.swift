import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

extension Audience {
    var composerName: String { self == .everyone ? "Everyone" : name }
}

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
    @State private var audienceBottom: CGFloat = .infinity
    @State private var postTop: CGFloat = 0
    @State private var posting = false
    @State private var submission: (id: UUID, audience: Audience, title: String, body: String, attachments: [UUID])?
    @State private var photos: [Attachment] = []
    @State private var choosingPhotos = false
    @State private var preparing = false
    @State private var photoProblem: String?
    @State private var capture = AudioCapture()
    @State private var importingAudio = false
    @State private var video = VideoPick()
    /// The handed-back post on screen, kept until this one is posted or thrown away.
    @State private var restored: UUID?
    @State private var tookDraft = false
    @State private var pickingFile = false
    @State private var pickingReader = false
    @State private var usingCamera = false
    @State private var editingCloseFriends = false

    static func attachments(for kind: Kind, photos: [Attachment], video: [Attachment], audio: Attachment?) -> [Attachment] {
        switch kind {
        case .text: []
        case .photo: Array(photos.prefix(MediaLimits.photos))
        case .video: video
        case .audio: audio.map { [$0] } ?? []
        }
    }

    private var attachments: [Attachment] {
        Self.attachments(for: kind, photos: photos, video: video.attachments, audio: capture.clip)
    }

    var body: some View {
        let theme = Theme.current
        let tags = PostTags.find(in: title + " " + text)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    switch kind {
                    case .text: EmptyView()
                    case .photo: photoSection
                    case .video: VideoPickSection(pick: video)
                    case .audio: audioSection
                    }
                    if kind != .photo, preparing { ProgressView().frame(maxWidth: .infinity) }
                    if let photoProblem {
                        Text(photoProblem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                    HStack(spacing: Space.s3) {
                        Image(systemName: "square.and.pencil").foregroundStyle(theme.textSecondary.color)
                        TextField("Title (optional)", text: $title, prompt: .prompt("Title (optional)"))
                            .accessibilityLabel("Optional post title")
                    }
                    .raisedField()

                    VStack(alignment: .leading, spacing: Space.s2) {
                        MentionEditor(text: $text, active: writing, peopleOnly: true) { words in
                            TextField("", text: words, prompt: .prompt(kind == .text ? "Write a post…" : "Caption"), axis: .vertical)
                                .font(Typeface.body)
                                .lineLimit(4...20)
                                .focused($writing)
                                .raisedField(.block)
                                .accessibilityLabel(kind == .text ? "Post" : "Caption")
                        }
                        let limit = PostLimits.bodyLimit(hasMedia: kind != .text)
                        if !tags.isEmpty || text.count > limit * 4 / 5 {
                            HStack(spacing: Space.s2) {
                                Text(tags.map { "#" + $0 }.joined(separator: " ")).foregroundStyle(theme.accent.color)
                                Spacer()
                                if text.count > limit * 4 / 5 {
                                    Text("\(text.count) / \(limit)")
                                        .foregroundStyle(text.count > limit ? theme.danger.color : theme.textSecondary.color)
                                }
                            }
                            .font(Typeface.caption)
                        }
                    }
                    kindRow.disabled(preparing || capture.state == .recording)
                    SectionLabel("Who can see it", sentenceCase: true)
                    audienceRows
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { audienceBottom = $0 }
                }
                .padding(Space.s4)
                // The composer closes on acknowledgment, so keep its fields tied to the draft being sent.
                .disabled(posting)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                ModuleHeader("New post", backTitle: "Cancel") {
                    if let restored { Task { await model.dropReturnedPost(restored) } }
                    onClose()
                }
                .disabled(posting)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .background(Backdrop())
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                postButton
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { postTop = $0 }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .background(Backdrop())
            }
            .noticeBanner($model.notice)
            .background(Backdrop().ignoresSafeArea())
            .hidesNavigationBar()
            .sheet(isPresented: $editingCloseFriends) { CloseFriendsView(model: model) { editingCloseFriends = false } }
            .picksFiles(isPresented: $importingAudio, types: [.audio]) { urls in
                if let url = urls.first { Task { await capture.pick(url) } }
            }
            .photoChooser(isPresented: $choosingPhotos, limit: max(1, MediaLimits.photos - photos.count),
                          sources: attachSources) { await addPhotos($0) }
            .picksFiles(isPresented: $pickingFile, types: [.image]) { urls in
                guard let url = urls.first else { return }
                Task {
                    do {
                        let data = try await Task.detached(priority: .userInitiated) {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            return try Data(contentsOf: url, options: .mappedIfSafe)
                        }.value
                        await addPhotos([.photo(data, type: nil)])
                    } catch { photoProblem = "That photo couldn't be opened." }
                }
            }
            .sheet(isPresented: $pickingReader) {
                if let source = model.readerAttachments {
                    ReaderFileSheet("Add from Reader", action: "Add", source: source, tooLarge: "Choose a photo up to 64 MB.",
                                    fits: { $0.mimeType.hasPrefix("image/") && $0.fits(in: ReaderAttachment.largest) }) { file in
                        let data = try await source.mailAttachment(file, maxBytes: ReaderAttachment.largest)
                        try Task.checkCancellation()
                        await addPhotos([.photo(data, type: nil)])
                    }
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $usingCamera) {
                CameraPicker(kinds: .photosAndVideos, longestVideo: MediaLimits.videoSeconds) { result in
                    usingCamera = false
                    if case .video(let url)? = result {
                        kind = .video
                        Task { await video.pick(url) }
                    }
                    if case .photo(let data)? = result { Task { await addPhotos([.photo(data, type: UTType.jpeg.identifier)]) } }
                }
                .ignoresSafeArea()
            }
            #endif
            .task { if !tookDraft { tookDraft = true; await takeDraft() } }
        }
        .interactiveDismissDisabled(!text.isEmpty || !title.isEmpty || !photos.isEmpty || capture.clip != nil || video.source != nil || video.prepared != nil)
        .onDisappear { if !usingCamera { capture.discard(); video.discard() } }
        .fullSheet()
    }

    private var attachSources: [AttachRow] {
        var rows: [AttachRow] = []
        #if os(iOS)
        if CameraPicker.isAvailable { rows.append(AttachRow(.camera) { usingCamera = true }) }
        #endif
        rows.append(AttachRow(.files) { pickingFile = true })
        if model.readerAttachments != nil { rows.append(AttachRow(.reader) { pickingReader = true }) }
        return rows
    }

    /// What goes with the words. Tapping the chosen one again goes back to words alone.
    private var kindRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.s2) {
                HeaderPill("Camera", systemImage: "camera") {
                    #if os(iOS)
                    if CameraPicker.isAvailable { usingCamera = true } else { choosingPhotos = true }
                    #else
                    choosingPhotos = true
                    #endif
                }
                .disabled(photos.count >= MediaLimits.photos)
                HeaderPill("Photos", systemImage: "photo.on.rectangle") {
                    if kind != .photo && !photos.isEmpty { kind = .photo } else if photos.count < MediaLimits.photos { choosingPhotos = true }
                }
                HeaderPill("Video", systemImage: "video", isProminent: kind == .video) { kind = kind == .video ? .text : .video }
                if model.onWriteArticle != nil || model.usesHomeSample {
                    HeaderPill("Article", systemImage: "doc.text") {
                        guard let write = model.onWriteArticle else { return }
                        if !title.isEmpty || !text.isEmpty || !attachments.isEmpty {
                            model.interruptedPost = (title, text, audience, attachments)
                        }
                        onClose()
                        write()
                    }
                }
                HeaderPill("Words", systemImage: "text.alignleft") { kind = .text }
                HeaderPill("Audio", systemImage: "mic", isProminent: kind == .audio) { kind = kind == .audio ? .text : .audio }
            }
            .padding(.vertical, Space.s1)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private var audienceRows: some View {
        let theme = Theme.current
        let count = model.usesHomeSample ? 8 : model.closeFriends.count
        return VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(Audience.allCases) { choice in
                if choice != Audience.allCases.first { Divider() }
                let available = model.usesHomeSample || !choice.isEncrypted || model.privateReason == nil
                HStack(spacing: Space.s3) {
                    Button { audience = choice } label: {
                        HStack(spacing: Space.s3) {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(choice.composerName).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                                if choice.isEncrypted {
                                    Text(choice == .closeFriends
                                         ? "Encrypted, \(count) \(count == 1 ? "person" : "people")"
                                         : "Encrypted")
                                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .disabled(!available)
                    .accessibilityAddTraits(audience == choice ? .isSelected : [])
                    if choice == .closeFriends, available, !model.usesHomeSample {
                        HeaderPill("Edit") { editingCloseFriends = true }
                    }
                    Button { audience = choice } label: {
                        Image(systemName: audience == choice ? "checkmark.circle.fill" : "circle")
                        .font(Typeface.title)
                        .foregroundStyle(audience == choice ? theme.accent.color : theme.textTertiary.color)
                    }
                    .buttonStyle(SoftPress())
                    .disabled(!available)
                    .accessibilityHidden(true)
                }
                .opacity(available ? 1 : 0.5)
            }
            if !model.usesHomeSample, let reason = model.privateReason {
                Text(reason).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
        .itemCard()
    }

    private var postButton: some View {
        let attachments = attachments
        let label = audienceBottom > postTop ? "Post · " + audience.composerName : "Post"
        return HeaderPill(posting ? "Posting…" : label, isProminent: true, expands: true) {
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

    // MARK: Photos

    private var photoSection: some View {
        let tile = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        return VStack(alignment: .leading, spacing: Space.s2) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s1), count: 3), spacing: Space.s1) {
                ForEach(photos) { photo in
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            if let image = PhotoDecode.image(photo.data, side: 320) {
                                Image(image, scale: 1, label: Text("Photo to post")).resizable().scaledToFill()
                            }
                        }
                        .clipShape(tile)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                photos.removeAll { $0.id == photo.id }
                                if photos.isEmpty { kind = .text }
                            } label: {
                                OnPhotoChip(systemImage: "xmark")
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityLabel("Remove this photo")
                        }
                }
            }
            if preparing { ProgressView().frame(maxWidth: .infinity) }

        }
    }

    /// Fills the composer with a post another module started, like a hike (issue 240). The person still
    /// picks who sees it and presses Post; nothing is posted from the draft alone.
    private func takeDraft() async {
        #if DEBUG
        if model.sampleScreen == "compose", title.isEmpty {
            title = "Sunrise at the pass"
            photos = ["dawn4", "lake4", "pine4"].compactMap { scene in
                DebugSampleAssets.picture(scene).map { Attachment(kind: .photo, data: $0) }
            }
            kind = .photo
            return
        }
        #endif
        if let asked = model.askPost {
            model.askPost = nil
            (title, text, audience) = ("", asked.text, asked.audience)
            return
        }
        guard let draft = model.takeComposerDraft() else {
            if title.isEmpty, text.isEmpty, attachments.isEmpty, let kept = model.interruptedPost {
                model.interruptedPost = nil
                restore((UUID(), kept.title, kept.body, kept.attachments))
                restored = nil
                audience = kept.audience
                return
            }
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
                kind = .photo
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
                if message.contains("in Settings") { SystemSettingsPill() }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity)
        .background(theme.highlight.color, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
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
