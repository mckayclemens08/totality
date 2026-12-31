import SwiftUI
import TotalityCore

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
    @FocusState private var writing: Bool
    @State private var draft = ""
    @State private var editing: GroupDocComment?
    @State private var deleting: GroupDocComment?
    @State private var menuID: String?
    @State private var expanded = false
    @State private var busy = false
    @State private var failure: String?

    public init(comments: [GroupDocComment], canComment: Bool, isBusy: Bool, titled: Bool = true,
                onPost: @escaping (String) async -> Bool) {
        self.comments = comments
        self.canComment = canComment
        self.isBusy = isBusy
        self.titled = titled
        self.onPost = onPost
    }

    public var body: some View {
        Group {
            if titled {
                VStack(alignment: .leading, spacing: Space.s3) { threads; composer }
            } else {
                ScrollView { threads.padding(.vertical, Space.s2) }
                    .safeAreaInset(edge: .bottom) { composer.padding(.top, Space.s2) }
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        #if DEBUG
        .onAppear {
            if sampleState == "sample", DebugSampleAssets.page == "m-comment" {
                menuID = comments.first { $0.author.lowercased() == username?.lowercased() && $0.resolved != true }?.id
            }
        }
        #endif
        .alert("Delete comment?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { comment in
            Button("Delete", role: .destructive) { Task { await send(.delete, comment) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var threads: some View {
        let resolved = comments.filter { $0.resolved == true }
        return VStack(alignment: .leading, spacing: Space.s3) {
            if titled { Text("Comments").font(Typeface.headline) }
            if comments.isEmpty { Text("No comments").font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color) }
            rows(comments.filter { $0.resolved != true })
            if !resolved.isEmpty {
                Button { expanded.toggle() } label: {
                    Label("\(resolved.count) resolved", systemImage: "checkmark")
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
                }
                MentionEditor(text: $draft, active: writing) { value in
                    TextField("", text: value, prompt: placeholder("Comment"), axis: .vertical)
                        .focused($writing).font(Typeface.callout).lineLimit(1...4).raisedField()
                }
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
        }
    }

    @ViewBuilder private func rows(_ items: [GroupDocComment]) -> some View {
        if !items.isEmpty {
            LazyVStack(spacing: Space.s3) {
                ForEach(items) { comment in
                    let own = comment.author.lowercased() == username?.lowercased() && comment.origin == nil && comment.copiedBy == nil
                    HStack(spacing: Space.s3) {
                        if sampleState == nil { MemberFace(comment.author) }
                        #if DEBUG
                        if sampleState != nil {
                            if own { Image(systemName: "person").frame(width: Metric.headerButton, height: Metric.headerButton).itemCard() }
                            else { PersonFace(photo: nil, name: "Dana Whitfield", diameter: Metric.headerButton) }
                        }
                        #endif
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(own ? "You" : comment.author).font(Typeface.headline)
                            CopiedCommentLabel(comment)
                            Text(MentionText.attributed(comment.text).linkingAddresses(webOnly: true))
                                .font(Typeface.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if canComment, change != nil, own || level >= 50 {
                            Button { menuID = comment.id } label: { Image(systemName: "ellipsis").touchTarget() }
                                .disabled(busy || isBusy).accessibilityLabel("Comment actions")
                                .popover(isPresented: Binding(get: { menuID == comment.id }, set: { if !$0 { menuID = nil } })) {
                                    VStack(alignment: .leading, spacing: Space.s4) {
                                        actions(comment, own: own)
                                    }
                                    .font(Typeface.body)
                                    .padding(Space.s4)
                                    .presentationCompactAdaptation(.popover)
                                }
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

extension EnvironmentValues {
    @Entry public var docSampleState: String? = nil
    @Entry public var docCommentLevel: Int = 0
}
