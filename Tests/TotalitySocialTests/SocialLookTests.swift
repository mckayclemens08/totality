import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalitySocial

@MainActor
@Suite struct SocialLookTests {
    /// The narrowest iPhone is 320 points wide. A video is laid out like any other picture this size.
    @Test(arguments: [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920), CGSize(width: 4000, height: 600)])
    func aStoryNeverWidensThePage(picture: CGSize) throws {
        let page = ZStack {
            StoryStage {
                Color.red.frame(idealWidth: picture.width, idealHeight: picture.height)
                    .aspectRatio(picture.width / picture.height, contentMode: .fill)
            }
            HStack { Color.blue.frame(width: 44, height: 44); Spacer(); Color.blue.frame(width: 44, height: 44) }
        }
        let renderer = ImageRenderer(content: page)
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: 320, height: 568)
        let image = try #require(renderer.cgImage)
        #expect(image.width == 320)
        #expect(image.height == 568)
    }

    @Test func anOpenPostTakesTheBottomBarsPlace() {
        let model = SocialModel.isolatedSample("empty", page: nil)
        #expect(model.showsListNavigation)
        let screen = UUID()
        model.openPostScreens.insert(screen)
        #expect(!model.showsListNavigation)
        model.openPostScreens.remove(screen)
        #expect(model.showsListNavigation)
    }

    @Test func alertsAboutOnePersonNameThem() {
        let like = SocialActivity(kind: .like, id: UUID(), username: "ana_reyes", displayName: "Ana", post: UUID(), date: Date())
        #expect(SocialNotifications.note(like).person == "ana_reyes")
        let two = SocialActivity(kind: .like, id: UUID(), username: "sam_okafor", displayName: "Sam", post: like.post, date: Date())
        // A count of likes is about the post, not one person.
        #expect(SocialNotifications.groupLikes([like, two]).map(\.person) == [nil])
    }

    @Test func theSampleKnowsWholeNamesForItsCommentFaces() {
        let model = SocialModel.isolatedSample("sample", page: "post")
        #expect(model.sampleName("dana_w") == "Dana Whitfield")
        #expect(model.sampleName("ana_reyes") == "Ana Reyes")
    }
}
