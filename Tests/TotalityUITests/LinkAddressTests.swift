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
}
