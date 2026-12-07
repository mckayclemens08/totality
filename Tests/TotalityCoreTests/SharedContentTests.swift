import Foundation
import Testing
@testable import TotalityCore

private let postID = UUID(uuidString: "6F1D2B3A-0C4E-4A5B-8D7F-1A2B3C4D5E6F")!

private func postRef(_ title: String = "Finally got up to Delicate Arch") -> ContentRef {
    ContentRef(module: .social, kind: .post, id: postID, keyRef: .plain, preview: .init(title: title))
}

@Suite struct SharedContentTests {
    @Test func liveLinksCarryOnlyRoomAndItemIDs() throws {
        for kind in [SharedRoomLink.Kind.doc, .list] {
            let link = try #require(SharedRoomLink(kind: kind, room: "!MoabCrew:usetotality.com", item: postID))
            let request = ShareRequest(roomLink: link, title: "Private Moab trip plan")
            let parsed = try #require(SharedContentLink.parse(request.messageText))
            #expect(parsed.roomLink == link && parsed.author == nil)
            #expect(!request.messageText.contains("Private"))
            #expect(SharedContentLink.summary(of: request.messageText) == "Shared a \(kind.noun)")
            #expect(SharedContentLink.parse(request.messageText + "&title=Plan") == nil)
        }
        #expect(SharedRoomLink(kind: .doc, room: "local-note", item: postID) == nil)
        let ownerLocal = ContentRef(module: .reader, kind: .note, id: postID, keyRef: .crk(objectID: postID), preview: .init(title: "Moab plan"))
        #expect(SharedContentLink.parse(SharedContentLink.text(for: ownerLocal))?.roomLink == nil)
    }

    @Test func reviewedMessageMatchesThePreviewAndRefusesPrivateURLShapes() throws {
        let url = try #require(URL(string: "https://www.openstreetmap.org/relation/1084152"))
        let request = ShareRequest(module: .hiking, kind: .hike, title: "Timpanogos via Aspen Grove", publicLink: url, disclosure: "Trail summary")
        #expect(request.messageText == "Timpanogos via Aspen Grove\n\(url.absoluteString)")
        #expect(request.link == url && SharedContentLink.parse(request.messageText) == nil)
        #expect(ShareRequest.sentNote("  Saturday morning? \n") == "Saturday morning?")
        for rejected in ["file:///tmp/permit.pdf", "https://192.168.1.10/map", "https://trails.local/map", "https://person@maps.example.org"] {
            let url = try #require(URL(string: rejected))
            #expect(ShareRequest.shareableWebLink(url) == nil)
        }
    }
    @Test func onlyTheOriginatingScreenAndAccountCanPresentAChatShare() {
        let revision = UUID()
        let session = ContentSession(owner: "maya", revision: revision)
        let request = ShareRequest(ref: postRef(), author: "maya", authorName: "Maya",
                                   snippet: "Delicate Arch", link: nil, linkReason: nil)
        let social = PendingChatShare(request: request, session: session, presenter: .social)
        let home = PendingChatShare(request: request, session: session, presenter: nil)
        #expect(social.canPresent(session: session, presenter: .social))
        #expect(!social.canPresent(session: session, presenter: nil))
        #expect(!home.canPresent(session: session, presenter: .social))
        #expect(home.canPresent(session: session, presenter: nil))
        #expect(!home.canPresent(session: nil, presenter: nil))
        #expect(!social.canPresent(session: ContentSession(owner: "jonah", revision: revision), presenter: .social))
        #expect(!social.canPresent(session: ContentSession(owner: "maya", revision: UUID()), presenter: .social))
        #expect(social.id != home.id)
    }

    @Test("A shared post's message carries the id and the author's handle, never its words")
    func textHoldsNoContent() {
        let text = SharedContentLink.text(for: postRef(), author: "Maya")
        #expect(text == "totality://share/social/post/6f1d2b3a-0c4e-4a5b-8d7f-1a2b3c4d5e6f?by=maya")
        #expect(!text.contains("Delicate"))
    }

    @Test func roundTrips() throws {
        let shared = try #require(SharedContentLink.parse(SharedContentLink.text(for: postRef(), author: "maya")))
        #expect(shared.ref.id == postID && shared.ref.module == .social && shared.ref.kind == .post)
        #expect(shared.author == "maya")
        let bare = try #require(SharedContentLink.parse(SharedContentLink.text(for: postRef())))
        #expect(bare.author == nil)
    }

    @Test("Only a message that is exactly one link becomes a card")
    func rejectsEverythingElse() {
        let link = SharedContentLink.text(for: postRef())
        #expect(SharedContentLink.parse("look at " + link) == nil)
        #expect(SharedContentLink.parse(link + " wow") == nil)
        #expect(SharedContentLink.parse("totality://share/social/post/not-a-uuid") == nil)
        #expect(SharedContentLink.parse("totality://share/nowhere/post/\(postID)") == nil)
        #expect(SharedContentLink.parse("totality://share/social/photo") == nil)
        #expect(SharedContentLink.parse("https://example.com/share/social/post/\(postID)") == nil)
        #expect(SharedContentLink.parse("hello") == nil)
    }

    @Test("A handle with odd characters is dropped rather than carried")
    func oddHandlesAreDropped() throws {
        #expect(!SharedContentLink.text(for: postRef(), author: "ma ya&x=1").contains("by="))
        let parsed = try #require(SharedContentLink.parse(SharedContentLink.text(for: postRef()) + "?by=maya%20x"))
        #expect(parsed.author == nil)
    }

    @Test func theChatListSaysSharedAPost() {
        #expect(SharedContentLink.summary(of: SharedContentLink.text(for: postRef())) == "Shared a post")
        #expect(SharedContentLink.summary(of: "See you at 6") == nil)
    }

    @Test("A send reaches at most ten chats, once each")
    func limitsTargets() {
        let many = (0..<14).map { "!chat\($0)" }
        #expect(ShareLimits.limited(many).count == 10)
        #expect(ShareLimits.limited(["!a", "!b", "!a"]) == ["!a", "!b"])
        #expect(ShareLimits.canSend(selected: 1) && ShareLimits.canSend(selected: 10))
        #expect(!ShareLimits.canSend(selected: 0) && !ShareLimits.canSend(selected: 11))
    }

    @Test func requestSendsTheLinkNotTheSnippet() {
        let request = ShareRequest(ref: postRef(), author: "maya", authorName: "Maya Reyes", snippet: "Finally got up", link: nil, linkReason: "off")
        #expect(request.messageText.contains("maya") && !request.messageText.contains("Finally"))
        #expect(request.id == postID)
    }

    @Test @MainActor func openLinksPreferenceRoutesWebVersusSafariAndKeepsSystemAndRejections() throws {
        let suiteName = "link-pref-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let store = LinkPreferences(defaults: defaults)
        #expect(store.destination == .totality)

        store.destination = .safari
        let reloaded = LinkPreferences(defaults: defaults)
        #expect(reloaded.destination == .safari)

        let page = URL(string: "https://example.org/story")!
        let mail = URL(string: "mailto:hello@example.org")!
        let tel = URL(string: "tel:5551234")!
        let js = URL(string: "javascript:alert(1)")!
        let creds = URL(string: "https://user:pass@example.org/")!

        #expect(ContentLink.resolvedDestination(for: page, preference: .totality) == .web)
        #expect(ContentLink.resolvedDestination(for: page, preference: .safari) == .system)
        #expect(ContentLink.resolvedDestination(for: mail, preference: .totality) == .system)
        #expect(ContentLink.resolvedDestination(for: tel, preference: .safari) == .system)
        #expect(ContentLink.resolvedDestination(for: js, preference: .totality) == nil)
        #expect(ContentLink.resolvedDestination(for: creds, preference: .safari) == nil)
    }
}
