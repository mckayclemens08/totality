import Testing
@testable import TotalityCore

/// Walkthrough 2026-12-13: an article went out titled "Title", the editor's placeholder.
struct ArticleTitleTests {
    private func submission(_ title: String) -> ArticleSubmission {
        ArticleSubmission(title: title, markdown: "Kant's first critique, in brief.", draft: ArticleDraft(), audience: .friends)
    }

    @Test func placeholderTitlesCantPublish() {
        #expect(submission("Title").problem != nil)
        #expect(submission(" untitled ").problem != nil)
        #expect(submission("").problem != nil)
    }

    @Test func realTitlesCanPublish() {
        #expect(submission("Reading the Critique of Pure Reason").problem == nil)
    }
}
