import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@Suite struct LinkAddressTests {
    @Test func aWebAddressInPlainWordsCanBeTapped() {
        let linked = AttributedString("Map: https://a.example/map or dana@usetotality.com").linkingAddresses(webOnly: true)
        #expect(linked.runs.compactMap(\.link) == [URL(string: "https://a.example/map")!])
        #expect(linked.runs.contains { $0.link != nil && $0.underlineStyle == .single })
        #expect(AttributedString("dana@usetotality.com").linkingAddresses().runs.compactMap(\.link).count == 1)
    }

    @Test func nothingElseBecomesALink() {
        #expect(AttributedString("javascript:alert(1)").linkingAddresses().runs.compactMap(\.link).isEmpty)
        #expect(AttributedString("https://me:pw@a.example").linkingAddresses().runs.compactMap(\.link).isEmpty)
    }

    /// The words around a name, and any emoji before it, don't shift where its link lands.
    @Test func aNameInAPostOpensThatPerson() {
        let words = "🏔️ With @Priya_k and @jordan, see https://a.example/@maya or mail sam@usetotality.com"
        let linked = AttributedString(words).linkingPeople()
        let found = linked.runs.compactMap { run in run.link.map { (String(linked[run.range].characters), $0) } }
        #expect(found.map(\.0) == ["@Priya_k", "@jordan"])
        #expect(found.map(\.1) == [Mention.person(handle: "priya_k").url, Mention.person(handle: "jordan").url])
        #expect(String(linked.characters) == words)
        // A pasted mention that's saved another way is left alone, and the name after it still opens.
        let pasted = AttributedString("@[Trip](totality:person/alice) @bob_").linkingPeople()
        #expect(pasted.runs.compactMap { run in run.link.map { _ in String(pasted[run.range].characters) } } == ["@bob_"])
    }
}
