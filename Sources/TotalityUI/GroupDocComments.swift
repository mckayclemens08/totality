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

/// Comments under a group doc, list or database, and a box to add one: one implementation for every doc host.
public struct GroupDocCommentsSection: View {
    let comments: [GroupDocComment]
    let canComment: Bool
    let isBusy: Bool
    /// Sends a comment; true when it was posted, so the box clears.
    let onPost: (String) async -> Bool
    @FocusState private var writing: Bool
    @State private var draft = ""

    public init(comments: [GroupDocComment], canComment: Bool, isBusy: Bool, onPost: @escaping (String) async -> Bool) {
        self.comments = comments
        self.canComment = canComment
        self.isBusy = isBusy
        self.onPost = onPost
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Comments")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            ForEach(comments) { comment in
                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack(spacing: Space.s2) {
                        Text(comment.author)
                            .font(Typeface.caption.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        Text(comment.date.formatted(date: .abbreviated, time: .shortened))
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    CopiedCommentLabel(comment)
                    Text(MentionText.attributed(comment.text).linkingAddresses(webOnly: true))
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .itemCard()
            }
            if canComment {
                HStack(alignment: .bottom, spacing: Space.s2) {
                    MentionEditor(text: $draft, active: writing) { value in
                        TextField("", text: value, prompt: placeholder("Write a comment…"), axis: .vertical)
                            .focused($writing)
                            .font(Typeface.callout)
                            .lineLimit(1...4)
                            .raisedField()
                    }
                    HeaderPill("Post", isProminent: true) {
                        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { if await onPost(text) { draft = "" } }
                    }
                    .disabled(isBusy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    // Level with the box while it's one line, and with its last line after that.
                    .frame(minHeight: Space.s7)
                }
            }
        }
        .padding(.top, Space.s2)
    }
}
