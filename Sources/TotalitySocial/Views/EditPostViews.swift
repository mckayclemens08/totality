import SwiftUI
import TotalityCore
import TotalityUI

/// A post's words, filled in, to change. Who can see it isn't offered: an edit never changes it.
struct EditPostView: View {
    @Bindable var model: SocialModel
    let post: SocialPost
    let onClose: () -> Void
    @State private var title: String
    @State private var text: String
    @State private var saving = false

    init(model: SocialModel, post: SocialPost, onClose: @escaping () -> Void) {
        self.model = model
        self.post = post
        self.onClose = onClose
        _title = State(initialValue: post.title ?? "")
        _text = State(initialValue: post.body)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                TextField("Title (optional)", text: $title, prompt: .prompt("Title (optional)"))
                    .raisedField()
                TextField(post.media.isEmpty ? "Post" : "Caption", text: $text, prompt: .prompt(post.media.isEmpty ? "Post" : "Caption"), axis: .vertical)
                    .lineLimit(5...14)
                    .raisedField(.block)
                HeaderPill(saving ? "Saving…" : "Save", isProminent: true, expands: true) {
                    Task {
                        saving = true
                        if await model.edit(post, title: title, body: text) { onClose() }
                        saving = false
                    }
                }
                .disabled(saving || PostLimits.problem(title: title, body: text, hasMedia: !post.media.isEmpty) != nil)
                .frame(maxWidth: .infinity)
            }
            .disabled(saving)
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .sheetHeader("Edit post", close: "Cancel", isCloseDisabled: saving, onClose: onClose)
        .noticeBanner($model.notice)
        .interactiveDismissDisabled(saving || title != (post.title ?? "") || text != post.body)
    }
}

/// What an edited post said before, for the people who can see it now.
struct PostVersionsView: View {
    let model: SocialModel
    let post: SocialPost
    let onClose: () -> Void
    @State private var versions: [PostVersion]?
    @State private var loaded = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let versions, !versions.isEmpty {
                    ForEach(versions, id: \.self) { version in
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(version.date.formatted(date: .abbreviated, time: .shortened))
                                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            if let title = version.title { Text(title).font(Typeface.headline) }
                            if !version.body.isEmpty { Text(version.body).font(Typeface.body) }
                        }
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                } else if !loaded {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text(versions == nil ? "Earlier versions didn't load." : "No earlier versions")
                        .font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .sheetHeader("Earlier versions", onClose: onClose)
        .halfSheet()
        .task {
            versions = await model.versions(of: post)
            loaded = true
        }
    }
}
