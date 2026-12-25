import SwiftUI
import TotalityCore
import TotalityUI

/// Who an article is from: you, or a group with your username under it, as readers will see it.
struct ArticlePublisherRow<Trailing: View>: View {
    let group: ArticleGroup?
    let username: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let group { GroupFace(group.name) } else if let username { MemberFace(username, opens: false) }
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(group?.name ?? "You").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                if let username {
                    Text(group == nil ? "@\(username)" : "by @\(username)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: Space.s2)
            trailing
        }
        .contentShape(Rectangle())
    }
}

/// "Publish as" (approved mockup 2026-12-24): you, then the groups you own or are an admin of.
struct ArticlePublisherPicker: View {
    let chosen: ArticleGroup?
    let username: String?
    let model: ReaderModel
    let choose: (ArticleGroup?) -> Void

    private enum Phase { case loading, ready([ArticleGroupChoice]), failed(String) }
    @State private var phase = Phase.loading

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Button { choose(nil) } label: {
                    ArticlePublisherRow(group: nil, username: username) { TickMark(isDone: chosen == nil) }.itemCard()
                }
                .buttonStyle(SoftPress())
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(chosen == nil ? .isSelected : [])
                switch phase {
                case .loading:
                    SectionLabel("Groups")
                    VStack(spacing: Space.s4) {
                        PlaceholderRow(first: 0.50, second: 0.30)
                        PlaceholderRow(first: 0.40, second: 0.30)
                    }
                    .itemCard()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Opening groups")
                case .failed(let detail):
                    ProblemCard("Couldn’t load groups", systemImage: "exclamationmark.triangle", detail: detail) {
                        HeaderPill("Try again", isProminent: true, expands: true) { Task { await load() } }
                    }
                case .ready(let choices):
                    if !choices.isEmpty {
                        SectionLabel("Groups")
                        VStack(spacing: Space.s4) {
                            ForEach(choices) { choice in row(choice) }
                        }
                        .itemCard()
                        Text("Readers see the group’s name and your username.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Publish as")
        .task { await load() }
    }

    private func load() async {
        phase = .loading
        do {
            phase = .ready(try await model.articleGroups?() ?? [])
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    @ViewBuilder
    private func row(_ choice: ArticleGroupChoice) -> some View {
        let isChosen = choice.group != nil && choice.group?.page == chosen?.page
        if let group = choice.group {
            Button { choose(group) } label: {
                content(choice) { TickMark(isDone: isChosen) }
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        } else {
            content(choice) { EmptyView() }.accessibilityElement(children: .combine)
        }
    }

    private func content(_ choice: ArticleGroupChoice, @ViewBuilder trailing: () -> some View) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            GroupFace(choice.name)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(choice.name)
                    .font(Typeface.body)
                    .foregroundStyle((choice.group == nil ? theme.textSecondary : theme.textPrimary).color)
                Text(choice.detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: Space.s2)
            trailing()
        }
        .contentShape(Rectangle())
    }
}

/// A group doc's text on its way to being an article: synced blocks as their text, no attachments.
struct DocArticle: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let body: String
    let group: ArticleGroup?

    var draft: ArticleDraft {
        var draft = ArticleDraft()
        draft.group = group
        return draft
    }
}

/// The article screen on a copy of a doc. The copy joins the person's own docs only once it's saved or published, so
/// closing the screen leaves nothing behind.
struct DocArticleView: View {
    let article: DocArticle
    let model: ReaderModel
    @State private var copy = DocArticleCopy()

    var body: some View {
        ArticlePublishingView(title: article.title, markdown: article.body, draft: article.draft, model: model) { draft in
            try await copy.save(draft, of: article, in: model)
        }
    }
}

/// Makes one draft however often it's saved.
@MainActor
final class DocArticleCopy {
    private(set) var item: UUID?

    func save(_ draft: ArticleDraft?, of article: DocArticle, in model: ReaderModel) async throws {
        if let item {
            try await model.saveArticleDraft(item, draft: draft)
        } else {
            item = try await model.newArticle(title: article.title, body: article.body, draft: draft)
        }
    }
}
