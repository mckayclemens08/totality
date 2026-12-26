import Foundation
import Testing
@testable import TotalitySocial

@Suite("Stage 1 social alerts")
struct Stage1AlertsTests {
    @Test("SocialNotifications attaches comment ID on comment and reply alerts (alerts-check cause 6)")
    @MainActor
    func socialCommentID() {
        let postID = UUID()
        let commentID = UUID()
        let item = SocialActivity(
            kind: .comment, id: commentID, username: "alice", displayName: "Alice",
            post: postID, postSnippet: "Nice shot", snippet: "Thanks!", date: Date()
        )
        let alert = SocialNotifications.note(item)
        #expect(alert.target.item == postID.uuidString)
        #expect(alert.target.comment == commentID.uuidString)
    }
}
