import SwiftUI
import TotalityCore
#if os(iOS)
import AVFoundation
import Speech
#endif

/// Says a comment is somebody's copy of another person's words. Every list of doc comments shows it.
public struct CopiedCommentLabel: View {
    private let comment: GroupDocComment

    public init(_ comment: GroupDocComment) { self.comment = comment }

    public var body: some View {
        if let copier = comment.copiedBy {
            Label("Copied by @\(copier)", systemImage: "doc.on.doc")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
        }
    }
}

/// Other comment surfaces omit the optional document resolution action.
public struct CommentActions: View {
    let edit: (() -> Void)?
    let resolve: (() -> Void)?
    let resolved: Bool
    let delete: (() -> Void)?

    public init(edit: (() -> Void)?, resolve: (() -> Void)? = nil, resolved: Bool = false, delete: (() -> Void)?) {
        self.edit = edit
        self.resolve = resolve
        self.resolved = resolved
        self.delete = delete
    }

    public var body: some View {
        if let edit { Button("Edit", systemImage: "square.and.pencil", action: edit) }
        if let resolve { Button(resolved ? "Reopen" : "Resolve", systemImage: "checkmark", action: resolve) }
        if let delete { Button("Delete", systemImage: "trash", role: .destructive, action: delete) }
    }
}

enum DocumentCommentControls {
    static func owns(_ comment: GroupDocComment, username: String?) -> Bool {
        comment.author.lowercased() == username?.lowercased() && comment.origin == nil && comment.copiedBy == nil
    }

    static func addingMention(to draft: String) -> String {
        draft + (draft.isEmpty || draft.last?.isWhitespace == true ? "@" : " @")
    }

    static func firstOpenReply(in comments: [GroupDocComment], username: String?) -> String? {
        comments.first { owns($0, username: username) && $0.resolved != true }?.id
    }

    static func showsMicrophone(draft: String, editing: Bool, listening: Bool) -> Bool {
        listening || (!editing && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

public struct GroupDocCommentsSection: View {
    let comments: [GroupDocComment]
    let canComment: Bool
    let isBusy: Bool
    let titled: Bool
    let onPost: (String) async -> Bool
    @Environment(\.docSampleState) private var sampleState
    @Environment(\.docUsername) private var username
    @Environment(\.changeDocComment) private var change
    @Environment(\.docCommentLevel) private var level
    @Environment(\.docFileVersions) private var versions
    #if DEBUG
    @Environment(\.dismiss) private var dismiss
    @State private var openedRequestedMenu = false
    #endif
    @FocusState private var writing: Bool
    @State private var draft = ""
    @State private var editing: GroupDocComment?
    @State private var deleting: GroupDocComment?
    @State private var menuID: String?
    @State private var expanded = false
    @State private var busy = false
    @State private var failure: String?
    #if os(iOS)
    @State private var dictation = CommentDictation()
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public init(comments: [GroupDocComment], canComment: Bool, isBusy: Bool, titled: Bool = true,
                onPost: @escaping (String) async -> Bool) {
        self.comments = comments
        self.canComment = canComment
        self.isBusy = isBusy
        self.titled = titled
        self.onPost = onPost
    }

    private var selectedComment: GroupDocComment? {
        guard let menuID, canComment, change != nil,
              let comment = comments.first(where: { $0.id == menuID }),
              owns(comment) || level >= 50 else { return nil }
        return comment
    }

    @ViewBuilder private var threadContent: some View {
        if titled {
            VStack(alignment: .leading, spacing: Space.s3) { threads; composer }
        } else {
            ScrollView { threads.padding(.vertical, Space.s2) }
                .safeAreaInset(edge: .bottom) { composer.padding(.top, Space.s2) }
        }
    }

    public var body: some View {
        Group {
            #if DEBUG
            if sampleState == "sample", DebugSampleAssets.page == "m-comment" {
                if selectedComment != nil {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    threadContent.padding(Space.s4)
                        .sheetHeader("Comments", onClose: { dismiss() })
                }
            } else { threadContent }
            #else
            threadContent
            #endif
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .accessibilityHidden(selectedComment != nil)
        .overlay {
            if let comment = selectedComment {
                ZStack {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { self.menuID = nil }
                    ViewThatFits(in: .vertical) {
                        actionCard(comment)
                        ScrollView { actionCard(comment) }
                    }
                    .frame(maxWidth: Metric.cover + Space.s8 + Space.s4)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { self.menuID = nil }
                }
            }
        }
        .onChange(of: selectedComment?.id) { if selectedComment == nil { menuID = nil } }
        #if DEBUG
        .onAppear {
            if !openedRequestedMenu, sampleState == "sample", DebugSampleAssets.page == "m-comment" {
                openedRequestedMenu = true
                menuID = DocumentCommentControls.firstOpenReply(in: comments, username: username)
            }
        }
        #endif
        .alert("Delete comment?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { comment in
            Button("Delete", role: .destructive) { Task { await send(.delete, comment) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func actionCard(_ comment: GroupDocComment) -> some View {
        VStack(spacing: 0) { actions(comment, own: owns(comment)) }
            .buttonStyle(CommentMenuButton())
            .labelStyle(CommentMenuLabel())
            .disabled(busy || isBusy)
            .background(Theme.current.surface.color, in: RoundedRectangle(cornerRadius: Radius.card))
            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
            .shadow(color: Theme.current.shadowDark.color, radius: Space.s4)
            .padding(.vertical, Space.s4)
    }

    private var threads: some View {
        let resolved = comments.filter { $0.resolved == true }
        return VStack(alignment: .leading, spacing: Space.s3) {
            if titled { Text("Comments").font(Typeface.headline) }
            if comments.isEmpty { Text("No comments").font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color) }
            rows(comments.filter { $0.resolved != true })
            if !resolved.isEmpty {
                Button { expanded.toggle() } label: {
                    Label { Text("\(resolved.count) resolved") } icon: {
                        Image(systemName: "checkmark").foregroundStyle(Theme.current.pine.color)
                    }
                        .font(Typeface.headline).frame(maxWidth: .infinity, alignment: .leading).itemCard()
                }
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if expanded { rows(resolved) }
            }
            if let failure { Text(failure).font(Typeface.caption).foregroundStyle(Theme.current.danger.color) }
        }
    }

    @ViewBuilder private var composer: some View {
        if canComment {
            HStack(alignment: .bottom, spacing: Space.s2) {
                if editing != nil {
                    HeaderButton("Cancel edit", systemImage: "xmark") { editing = nil; draft = "" }
                } else {
                    HeaderButton("Add mention", systemImage: "plus") {
                        draft = DocumentCommentControls.addingMention(to: draft)
                        writing = true
                    }
                }
                MentionEditor(text: $draft, active: writing && sampleState == nil) { value in
                    TextField("", text: value, prompt: placeholder("Comment"), axis: .vertical)
                        .focused($writing).font(Typeface.callout).lineLimit(1...4).raisedField()
                }
                #if os(iOS)
                if DocumentCommentControls.showsMicrophone(draft: draft, editing: editing != nil, listening: dictation.active) {
                    HeaderButton(dictation.active ? "Stop dictation" : "Dictate comment", systemImage: dictation.active ? "stop.fill" : "mic") {
                        if dictation.active { dictation.stop() }
                        else {
                            writing = false
                            failure = nil
                            dictation.start { draft = $0 } failed: { failure = $0 }
                        }
                    }
                    .disabled(isBusy || busy)
                } else { sendButton }
                #else
                sendButton
                #endif
            }
            #if os(iOS)
            .onDisappear { dictation.stop() }
            .onChange(of: scenePhase) { if scenePhase == .background { dictation.stop() } }
            .onChange(of: writing) { if writing { dictation.stop() } }
            #endif
        }
    }

    private var sendButton: some View {
        HeaderButton(editing == nil ? "Post" : "Save", systemImage: editing == nil ? "arrow.up" : "checkmark") {
            let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            Task {
                if let editing { await send(.edit, editing, text: value) }
                else {
                    busy = true
                    if await onPost(value) { draft = ""; failure = nil }
                    else { failure = "Couldn’t post comment." }
                    busy = false
                }
            }
        }
        .disabled(isBusy || busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func owns(_ comment: GroupDocComment) -> Bool {
        DocumentCommentControls.owns(comment, username: username)
    }

    @ViewBuilder private func rows(_ items: [GroupDocComment]) -> some View {
        if !items.isEmpty {
            LazyVStack(spacing: Space.s3) {
                ForEach(items) { comment in
                    let own = owns(comment)
                    HStack(spacing: Space.s3) {
                        if sampleState == nil { MemberFace(comment.author) }
                        #if DEBUG
                        if sampleState != nil {
                            if own {
                                Image(systemName: "person")
                                    .foregroundStyle(Theme.current.bg.color)
                                    .frame(width: Metric.groupFace, height: Metric.groupFace)
                                    .background(Theme.current.textTertiary.color, in: RoundedRectangle(cornerRadius: Space.s3))
                                    .accessibilityHidden(true)
                            }
                            else { PersonFace(photo: nil, name: "Dana Whitfield", diameter: Metric.headerButton) }
                        }
                        #endif
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(own ? "You" : comment.author).font(Typeface.headline)
                            CopiedCommentLabel(comment)
                            if let older = GroupFileVersion.version(of: comment.date, in: versions) {
                                Text("On the version from \(older.date.formatted(.dateTime.month(.wide).day()))")
                                    .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                            }
                            Text(MentionText.attributed(comment.text).linkingAddresses(webOnly: true))
                                .font(Typeface.tileRow).foregroundStyle(Theme.current.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if canComment, change != nil, own || level >= 50 {
                            Button {
                                writing = false
                                menuID = comment.id
                            } label: { Image(systemName: "ellipsis").touchTarget() }
                                .disabled(busy || isBusy).accessibilityLabel("Comment actions")
                        }
                    }
                    .contextMenu {
                        if canComment, change != nil, own || level >= 50 { actions(comment, own: own) }
                    }
                    .accessibilityHint(comment.date.formatted(date: .abbreviated, time: .shortened))
                    if comment.id != items.last?.id { Divider() }
                }
            }.itemCard()
        }
    }

    private func actions(_ comment: GroupDocComment, own: Bool) -> some View {
        CommentActions(
            edit: own ? { menuID = nil; editing = comment; draft = comment.text; writing = true } : nil,
            resolve: {
                menuID = nil
                Task { await send(comment.resolved == true ? .reopen : .resolve, comment) }
            },
            resolved: comment.resolved == true,
            delete: own ? { menuID = nil; deleting = comment } : nil
        )
    }

    private func send(_ action: GroupCommentChange.Action, _ comment: GroupDocComment, text: String? = nil) async {
        guard let change, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await change(GroupCommentChange(action, event: comment.id, text: text).encoded())
            if editing?.id == comment.id { editing = nil; draft = "" }
            failure = nil
        } catch { failure = "Couldn’t change comment." }
    }
}

#if os(iOS)
/// Dictation only fills a draft. Stop invalidates pending permission replies and
/// recognition callbacks before the user can type over the transcript.
@MainActor @Observable
private final class CommentDictation {
    private(set) var active = false
    private var generation = 0
    private var engine: AVAudioEngine?
    private var task: SFSpeechRecognitionTask?
    private var sessionActive = false

    func start(update: @escaping @MainActor @Sendable (String) -> Void,
               failed: @escaping @MainActor @Sendable (String) -> Void) {
        guard !active else { return }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            failed("On-device dictation is unavailable.")
            return
        }
        active = true
        let current = generation
        Task {
            let permission = await Self.permission()
            guard generation == current else { return }
            guard permission == .authorized, await AVAudioApplication.requestRecordPermission() else {
                guard generation == current else { return }
                stop()
                failed("Allow Speech Recognition and Microphone in Settings to dictate.")
                return
            }
            guard generation == current else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement)
                try session.setActive(true)
                sessionActive = true
                let recorder = AVAudioEngine()
                let input = recorder.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else {
                    stop()
                    failed("Microphone unavailable.")
                    return
                }
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = true
                request.addsPunctuation = true
                input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.feed(request))
                engine = recorder
                try recorder.start()
                task = recognizer.recognitionTask(with: request, resultHandler: Self.results { [weak self] words, done, error in
                    guard let self, self.generation == current else { return }
                    if let words { update(words) }
                    if error { failed("Dictation stopped. Try again.") }
                    if done || error { self.stop() }
                })
            } catch {
                stop()
                failed("Couldn’t start dictation.")
            }
        }
    }

    func stop() {
        guard active else { return }
        generation += 1
        active = false
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        task?.cancel()
        task = nil
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }

    nonisolated private static func permission() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    nonisolated private static func feed(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func results(_ deliver: @escaping @MainActor @Sendable (String?, Bool, Bool) -> Void)
        -> (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let words = result?.bestTranscription.formattedString
            let done = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in deliver(words, done, failed) }
        }
    }
}
#endif

private struct CommentMenuLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack { configuration.title; Spacer(); configuration.icon }
    }
}

private struct CommentMenuButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Typeface.body)
            .foregroundStyle(configuration.role == .destructive ? Theme.current.danger.color : Theme.current.textPrimary.color)
            .padding(.horizontal, Space.s4)
            .frame(maxWidth: .infinity, minHeight: Space.s7)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? Glass.fill : 1)
            .overlay(alignment: .bottom) { Divider() }
    }
}

extension EnvironmentValues {
    @Entry public var docSampleState: String? = nil
    @Entry public var docCommentLevel: Int = 0
    /// The file's versions, oldest first, so a comment on an older one says so.
    @Entry public var docFileVersions: [GroupFileVersion] = []
}
