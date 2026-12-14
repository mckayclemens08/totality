import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

@Suite struct WalkthroughRegressionTests {
    @Test(arguments: [(999, "999"), (1_300, "1.3K"), (12_000, "12K"), (1_200_000, "1.2M")])
    func compactBlueskyCounts(count: Int, expected: String) {
        #expect(BlueskyAPI.compactCount(count, locale: Locale(identifier: "en_US")) == expected)
    }

    @MainActor
    @Test(arguments: ["", "  \n", "Title", "  title  "])
    func placeholderTitleCannotBePublished(title: String) {
        let article = ArticleSubmission(title: title, markdown: "A walk along the Green River.",
                                        draft: ArticleDraft(), audience: .everyone)
        let problem = SocialModel.articlePublishProblem(article)
        #expect(problem == "Enter a title for your article before publishing.")
        #expect(SocialError.refused(problem ?? "").localizedDescription == problem)
    }

    @MainActor
    @Test func realArticleTitleCanBePublished() {
        let article = ArticleSubmission(title: "Morning on the Green River", markdown: "We launched at first light.",
                                        draft: ArticleDraft(), audience: .everyone)
        #expect(SocialModel.articlePublishProblem(article) == nil)
    }

    @Test(arguments: ["rowan.bsky.social", "@rowan.bsky.social", "@ @rowan.bsky.social"])
    func displayUsesOneAtSign(handle: String) {
        #expect(Handle.display(handle) == "@rowan.bsky.social")
    }
}
