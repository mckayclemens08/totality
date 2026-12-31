import SwiftUI
import TotalityCore
import TotalityUI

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
    var webPage: PublishPageSheet<SharedBlockText>?
    var startsOnWeb = false
    @State private var copy = DocArticleCopy()

    var body: some View {
        ArticlePublishingView(title: article.title, markdown: article.body, draft: article.draft, model: model, save: { draft in
            try await copy.save(draft, of: article, in: model)
        }, webPage: webPage, startsOnWeb: startsOnWeb)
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
