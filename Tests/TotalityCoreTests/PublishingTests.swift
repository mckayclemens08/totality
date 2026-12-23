import Foundation
import Testing
@testable import TotalityCore

struct PublishingTests {
    @Test func restoringQuestionsOnlyReopensAnAutomaticPause() {
        let manual = PublicFormStatus(slug: "club/rsvp", accepting: false, mine: true, waiting: 0)
        let automatic = PublicFormStatus(slug: "club/rsvp", accepting: false, mine: true, waiting: 0, pausedForQuestions: true)
        #expect(!manual.shouldAccept(formOpen: true))
        #expect(automatic.shouldAccept(formOpen: true))
        #expect(!automatic.shouldAccept(formOpen: false))
    }

    @Test func slugsFollowTheServerRule() {
        #expect(Publishing.slug(group: "Kiln Club", name: "Field notes: Week 2!") == "kiln-club/field-notes-week-2")
        #expect(Publishing.slug(group: "Café Øresund", name: "Été") == "cafe-resund/ete")
        #expect(Publishing.slug(group: "🔥", name: "—") == "group/page")
        let long = Publishing.slug(group: String(repeating: "a", count: 90), name: String(repeating: "b ", count: 50))
        let parts = long.split(separator: "/")
        #expect(parts.count == 2 && parts.allSatisfy { $0.count <= 60 && !$0.hasSuffix("-") })
        let suffixed = Publishing.slug(group: "Kiln Club", name: "Notes", suffixed: true)
        #expect(suffixed.hasPrefix("kiln-club/notes-") && suffixed.count == "kiln-club/notes-".count + 4)
        let pattern = /^[a-z0-9]+(-[a-z0-9]+)*\/[a-z0-9]+(-[a-z0-9]+)*$/
        for slug in [long, suffixed, Publishing.slug(group: "  A  B ", name: "--x--")] {
            #expect(slug.wholeMatch(of: pattern) != nil, "\(slug)")
        }
    }

    @Test func refusalsAreMatched() {
        func error(_ status: Int, _ body: String) -> PublishingError { RestPublishing.error(status: status, data: Data(body.utf8)) }
        #expect(error(409, #"{"code":"23505","details":"Key (slug)=(a/b) already exists."}"#) == .taken)
        #expect(error(409, #"{"code":"23505","details":"Key (doc_id)=(x) already exists."}"#) == .alreadyPublished)
        #expect(error(403, #"{"code":"42501"}"#) == .rejected)
        #expect(error(401, "{}") == .notSignedIn)
        #expect(error(500, "nope") == .failed)
    }

    @Test func urlsUseTheAppSite() {
        #expect(Publishing.pageURL("kiln-club/notes").absoluteString == "https://app.usetotality.com/p/kiln-club/notes")
        #expect(Publishing.formURL("kiln-club/sign-up").absoluteString == "https://app.usetotality.com/f/kiln-club/sign-up")
    }
}
